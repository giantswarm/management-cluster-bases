# Tunnelport

Include this base on management clusters that consume Teleport apps through
`RemoteApp` resources. Ensure the release namespace exists. The default is
`tunnelport-system`. Set both `spec.targetNamespace` and
`spec.values.installNamespace` when using a different namespace.

Consumers that use the chart's trust-bundle bot must enable
`spec.values.trustBundle.enabled` and set `spec.values.trustBundle.tokenName`
to the Teleport join token for the release's trust-bundle ServiceAccount.
Workloads mount the resulting Secret from their own namespace.

When adopting an existing release, preserve its Flux object names and
namespaces, Helm release name and target namespace, chart source, and trust
bundle settings. [Tunnelport onboarding](https://github.com/giantswarm/tunnelport/blob/main/ONBOARDING.md)
