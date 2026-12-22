# AWS Provider installation

## Quick links

- [Installing crossplane](../../../README.md)
- [Enabling providers and provider family members](../README.md)
- [Setting up a provider](#setting-up-a-provider)
- [Managed resource activation](#managed-resource-activation)
- [Using crossplane with IRSA](#using-crossplane-with-iam-roles-for-service-accounts)
  - [IAM Roles for crossplane service accounts](./setting-up-irsa.md)
- [Crossplane documentation](https://docs.crossplane.io/)
- [AWS CRD documentation](https://doc.crds.dev/github.com/upbound/provider-aws)

**Warning** These instructions are for AWS only. For Azure and Google Cloud
Platform please see the relevant provider reference documentation linked from
[Enabling providers and provider family members](../README.md).

## Setting up a provider

If `crossplane` has not already been enabled on your management cluster, please
see the [crossplane installation instructions](../../../README.md)

Inside your management clusters repository, you should now have a
`crossplane-providers` sub folder. Inside this, create a subfolder with the API
group of the family you wish to install. For example, if you want to install
`ec2.aws.upbound.io` then the directory will be called simply `ec2`.

```nohighlight
crossplane-providers/
├── ec2
│   └── kustomization.yaml
├── kms
│   └── kustomization.yaml
└── rds
    └── kustomization.yaml
```

> **Note** Once the `crossplane-providers/PROVIDER/kustomization.yaml` file has
> been created, it is safe to delete the `crossplane-providers/kustomization.yaml`
> file as this will be handled transparently by the
> [`crossplane-providers`](https://github.com/giantswarm/management-cluster-bases/blob/main/extras/crossplane/providers-kustomization.yaml)
> flux `kustomization`.
>
> If you do not delete this file, you must ensure that your provider is added
> to the list of resources referenced by
> `CUSTOMER_NAME-management-clusters/management-clusters/MC_NAME/crossplane-providers/kustomization.yaml`.
>
> ```yaml
> resources:
>   - ec2
>   - kms
>   - rds
> ```

Edit the following `Kustomization` and change all instances of `${PROVIDER}` to
match the directory name. Save this inside the specific provider directory as
`kustomization.yaml`. Set `${VERSION}` to the version you wish to have installed.

For the list of available versions, please see the [crossplane CRD reference
documentation for AWS](https://doc.crds.dev/github.com/upbound/provider-aws).

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - https://github.com/giantswarm/management-cluster-bases//extras/crossplane/providers/upbound/aws?ref=main
patches:
  - patch: |
      - op: replace
        path: /metadata/name
        value: provider-aws-${PROVIDER}
      - op: replace
        path: /spec/serviceAccountName
        value: upbound-provider-aws-${PROVIDER}
    target:
      kind: ControllerConfig
  - patch: |
      - op: replace
        path: /metadata/name
        value: provider-aws-${PROVIDER}
      - op: replace
        path: /spec/controllerConfigRef/name
        value: provider-aws-${PROVIDER}
      - op: add
        path: /spec/package
        value: gsoci.azurecr.io/giantswarm/upbound-provider-aws-${PROVIDER}:${VERSION}
    target:
      kind: Provider
  - patch: |
      - op: replace
        path: /metadata/name
        value: upbound-provider-aws-${PROVIDER}
    target:
      kind: ServiceAccount
  - patch: |
     - op: replace
       path: /metadata/name
       value: crossplane-use-psp-upbound-provider-aws-${PROVIDER}
     - op: replace
       path: /subjects/0/name
       value: upbound-provider-aws-${PROVIDER}
    target:
      kind: ClusterRoleBinding
```

## Managed resource activation

Crossplane v2 only creates a CRD for a managed resource kind when its
ManagedResourceDefinition (MRD) is activated by a
`ManagedResourceActivationPolicy`. This base ships the `default` policy in
[`managedresourceactivationpolicy.yaml`](../managedresourceactivationpolicy.yaml)
with an explicit list of the kinds used on Giant Swarm management clusters,
instead of Crossplane's default `activate: ["*"]`, which installs every kind
of every provider family member (more than 200 CRDs with the v1 providers,
about twice that from v2, which adds namespaced kinds) and costs
kube-apiserver memory.

The policy only applies to providers with the `SafeStart` capability, which
the Upbound AWS providers have from v2.0.0. Providers still on v1 keep all
their kinds active, whatever the policy lists. That applies to members a
management cluster adds itself with `${awsversion}` below v2.

To use a kind that is not listed, add a policy of your own next to the
provider in your management clusters repository. Policies are combined: an MRD
is active if any policy lists it.

```yaml
apiVersion: apiextensions.crossplane.io/v1alpha1
kind: ManagedResourceActivationPolicy
metadata:
  name: MC_NAME
spec:
  activate:
    - repositories.ecr.aws.upbound.io
```

Check the MRD names with:

```nohighlight
kubectl get managedresourcedefinitions
```

The `default` policy lists no kinds of `upbound-provider-aws-kms` and
`upbound-provider-aws-ram`, because no management cluster uses them. Crossplane
starts a provider revision with no active kinds at 0 replicas, so a kms or ram
revision that starts this way runs no pod. A revision that is already running
keeps its pod when its last kind goes away.

A management cluster that needs a kms or ram kind, for example for a
composition that creates a KMS key, needs a policy of its own for it first.
Without one, the API server rejects those objects where the CRD does not exist.
Where the CRD is still there from v1, the cleanup below removes it if it has no
objects.

An MRD cannot go back from `Active` to `Inactive`. Already-active, unused kinds
keep their CRDs until the MRD and the CRD are both deleted (the CRD also has
the provider revision as an owner). A provider with `SafeStart` then
re-creates the MRD as `Inactive`, without a CRD. A provider without
`SafeStart` (v1) re-creates it `Active`, so the check below skips the kinds
of those providers.

Deleting a CRD deletes all its objects, and managed resources with
`deletionPolicy: Delete` take their cloud resources with them. Only delete
CRDs that have no objects, and check the compositions deployed on the
management cluster first: a kind that no object uses today may still be
needed by the next composite resource.

Run the check in bash (zsh does not split `$keep` the same way). Any error
while listing a kind counts as "in use", so a provider restart or a missing
permission never puts a kind on the list:

```nohighlight
bash <<'SCRIPT' > unused.txt
set -f  # the policy patterns must not expand against local files
keep=$(kubectl get managedresourceactivationpolicies -o jsonpath='{.items[*].spec.activate[*]}') || exit 1
for mrd in $(kubectl get managedresourcedefinitions -o jsonpath='{range .items[?(@.spec.state=="Active")]}{.metadata.name}{"\n"}{end}'); do
  match=false; for p in $keep; do case "$mrd" in $p) match=true;; esac; done
  $match && continue
  # Skip kinds of providers without SafeStart: they would come back Active.
  rev=$(kubectl get managedresourcedefinition "$mrd" -o jsonpath='{.metadata.ownerReferences[?(@.controller==true)].name}') || continue
  if [ -n "$rev" ]; then
    caps=$(kubectl get providerrevisions.pkg.crossplane.io "$rev" -o jsonpath='{.status.capabilities}') || continue
    case "$caps" in *SafeStart*) ;; *) echo "SKIPPED, provider without SafeStart: $mrd" >&2; continue;; esac
  fi
  if ! out=$(kubectl get "$mrd" -A -o name 2>&1); then echo "ERROR, skipped: $mrd: $out" >&2; continue; fi
  if [ -n "$out" ]; then echo "IN USE, add to a policy: $mrd" >&2; continue; fi
  echo "$mrd"
done
SCRIPT
# review unused.txt, then:
xargs kubectl delete managedresourcedefinition < unused.txt
xargs kubectl delete crd < unused.txt
```

Then restart the provider pods. A provider that already watches a deleted
kind keeps logging errors for it until it restarts:

```nohighlight
kubectl -n crossplane delete pod -l pkg.crossplane.io/provider
```

The deleted MRDs come back `Inactive` within a minute or two. If one stays
missing for several minutes (seen with `upbound-provider-aws-sqs`), make
Crossplane reconcile the current revision of its provider with an annotation.
Set `mrd` to the missing MRD from `unused.txt` and `provider` to its provider:

```nohighlight
mrd=MRD_NAME
provider=upbound-provider-aws-sqs
rev=$(kubectl get providers.pkg.crossplane.io "$provider" -o jsonpath='{.status.currentRevision}')
kubectl annotate providerrevisions.pkg.crossplane.io "$rev" cleanup.giantswarm.io/reconcile="$(date +%s)" --overwrite
kubectl get managedresourcedefinition "$mrd" -o jsonpath='{.spec.state}{"\n"}'
```

The last command fails with `NotFound` while the MRD is missing. Repeat it until
it prints `Inactive`, for each missing MRD of this provider. Then remove the
annotation again in the same shell:

```nohighlight
kubectl annotate providerrevisions.pkg.crossplane.io "$rev" cleanup.giantswarm.io/reconcile-
```

## Moving `s3` to v2

Two things break when `upbound-provider-aws-s3` moves from v1 to v2.

**Before the bump**, move manifests that write `BucketLifecycleConfiguration`
at `v1beta2` to `v1beta1`, and let Flux or Helm apply them. v2 turns
`rule[].expiration`, `filter`, `abortIncompleteMultipartUpload` and
`noncurrentVersionExpiration` at `v1beta2` from objects into arrays, so a
`v1beta2` manifest written for v1 is rejected. `v1beta1` keeps its structure.
This lists who writes which version:

```nohighlight
kubectl get bucketlifecycleconfigurations.v1beta1.s3.aws.upbound.io -o json --show-managed-fields \
  | jq -r '.items[] | .metadata.name + " " + ([(.metadata.managedFields // [])[] | select(.manager != "provider") | .manager + "@" + .apiVersion] | unique | join(","))'
```

Server-side apply writers such as Flux then show up at `v1beta1`. Writers that
update instead of apply, such as Helm, keep their old `v1beta2` entry when the
upgrade changes nothing, so run the listing again after the move. With such an
entry left, the status patch below goes through the conversion webhook, which
was not tested; on that management cluster run the fix with
`--dry-run=server` first.

In v2, `filter[].objectSizeGreaterThan`, `filter[].objectSizeLessThan` and
`newerNoncurrentVersions` are numbers at both versions, in v1 they are
strings. A manifest that sets them has to change together with the bump.

**After the bump**, fix the status. The v1 provider wrote these fields into
`status.atProvider` of every `BucketLifecycleConfiguration` as strings, empty
when the spec does not set them. v2 cannot read a string there and stops
reconciling every
`BucketLifecycleConfiguration` on the management cluster
(crossplane-contrib/provider-upjet-aws#1980). The v1 provider writes them again
on every poll, so wait until the pod of the current revision is the only one
left:

```nohighlight
kubectl get providers.pkg.crossplane.io upbound-provider-aws-s3 -o jsonpath='{.spec.package}{" "}{.status.currentRevision}{"\n"}'
kubectl -n crossplane get pods -l pkg.crossplane.io/provider=upbound-provider-aws-s3 -L pkg.crossplane.io/revision
```

Then run the fix in bash. It reads and patches at `v1beta1`, the storage
version, so the objects need no conversion. To only validate the patches,
start it with `bash -s -- --dry-run=server` instead of `bash -s`:

```nohighlight
bash -s <<'SCRIPT'
set -euo pipefail
r=bucketlifecycleconfigurations.v1beta1.s3.aws.upbound.io
names=$(kubectl get "$r" -o jsonpath='{.items[*].metadata.name}')
for n in $names; do
  ops=$(kubectl get "$r" "$n" -o json | jq -c '[paths(scalars) as $p
    | select($p[0:2] == ["status", "atProvider"] and ($p[-1] | IN("objectSizeGreaterThan", "objectSizeLessThan", "newerNoncurrentVersions")))
    | select(getpath($p) | type == "string")
    | {op: "remove", path: ("/" + ($p | map(tostring) | join("/")))}]') || continue
  if [ "$ops" = "[]" ]; then continue; fi
  kubectl patch "$r" "$n" --subresource=status --type=json -p "$ops" "$@"
done
SCRIPT
```

Then restart the provider, so it lists the objects again without waiting for
its next retry, and check that they are `Synced`:

```nohighlight
kubectl -n crossplane delete pod -l pkg.crossplane.io/provider=upbound-provider-aws-s3
kubectl get bucketlifecycleconfigurations.v1beta1.s3.aws.upbound.io
```

Once the status is fixed and the objects reconcile again, v2 updates every
`BucketLifecycleConfiguration` whose spec sets no `filter` once: v1 observed
the rule with an empty `filter` (`prefix: ""`), and v2 writes it without one.
Both apply the rule to all objects in the bucket, and rule IDs, status and day
counts stay the same. Expect one `UpdatedExternalResource` event per object
and none on the polls after it. Objects whose spec sets `filter` were not
tested.

## Using `crossplane` with IAM Roles for Service Accounts

If you wish to use `IRSA` with the provider (recommended) you will first need
to set up a primary `AssumeRoleWithWebIdentity` for the crossplane service
accounts to inherit.

For detailed instructions on setting up the primary IAM role, please see the
documentation on [IAM roles for crossplane service accounts](./setting-up-irsa.md)

Once this role is available, the following patch needs to be applied to the
`ServiceAccount` used by the provider you are installing.

```yaml
  - patch: |
      - op: add
        path: /metadata/annotations/eks.amazonaws.com~1role-arn
        value: arn:aws:iam::${AWS_ACCOUNT_ID}:role/crossplane-assume-role
    target:
      kind: ServiceAccount
```
