# NFD Operator GitOps (OpenShift)

Deploys the upstream [Node Feature Discovery operator](https://github.com/kubernetes-sigs/node-feature-discovery-operator)
from GitHub to OpenShift with Argo CD.

- `deploy/kustomization.yaml` pulls the operator manifests straight from GitHub, pinned to commit `16e9b1f`.
- The upstream project publishes no arm64 operator image, so `deploy/build.yaml` builds it inside
  OpenShift from the same GitHub commit (BuildConfig -> ImageStream). The Deployment pulls from that.
- `deploy/nodefeaturediscovery.yaml` is the NFD instance (NFD v0.20.1).
- `deploy/worker-scc-rolebinding.yaml` lets the NFD worker mount host paths on OpenShift.
- `argocd/nfd-operator-app.yaml` is the Argo CD Application. Apply it once:

    kubectl --context minikube apply -f argocd/nfd-operator-app.yaml

To upgrade the operator, change the commit in `deploy/kustomization.yaml` and `deploy/build.yaml`.
