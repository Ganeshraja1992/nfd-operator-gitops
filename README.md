# NFD Operator GitOps (OpenShift)

Installs the Red Hat Node Feature Discovery operator on OpenShift through OLM, with Argo CD.
It reproduces what the customer's ACM `OperatorPolicy` (`nfd-operator-policy`) creates:

| OperatorPolicy field | Here |
|---|---|
| `operatorGroup` openshift-nfd -> openshift-nfd | `deploy/02-operatorgroup.yaml` |
| `subscription` nfd, channel stable, redhat-operators | `deploy/03-subscription.yaml` |
| `upgradeApproval: Automatic` | `installPlanApproval: Automatic` |
| `startingCSV: nfd.4.20.0-202603051149` | left out: this cluster is OpenShift 4.21, so its catalog only has `nfd.4.21.x` |

`deploy/04-nodefeaturediscovery.yaml` is the NFD instance the operator runs.
Because it installs through OLM, the operator shows under **Operators > Installed Operators**.

Apply the Argo CD Application once:

    kubectl --context minikube apply -f argocd/nfd-operator-app.yaml
