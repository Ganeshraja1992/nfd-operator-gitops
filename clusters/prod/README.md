# Onboarding the NFD operator on prod to GitOps

The Node Feature Discovery operator is already installed on prod through
OperatorHub (OLM), with a running `NodeFeatureDiscovery` instance. This hands
that existing install over to OpenShift GitOps **without reinstalling it**: Git
describes exactly what is running, so the first sync changes nothing, except
`installPlanApproval: Manual`, which stops automatic upgrades.

```
clusters/prod/
├── argocd-application.yaml   AppProject + Application (apply by hand, once)
├── export-prod.sh            fills openshift-nfd/ from the live prod cluster (read-only)
└── openshift-nfd/            what Argo CD syncs
    ├── kustomization.yaml
    ├── operatorgroup.yaml
    ├── subscription.yaml
    └── nfd-instance.yaml
```

The top-level `argocd/` and `deploy/` folders are the CRC test setup (fresh
install, auto-sync with prune). Do not point prod at them.

## 1. Back up prod (read-only)

```bash
oc get subscription,operatorgroup,csv,installplan,nodefeaturediscovery -n openshift-nfd -o yaml > prod-nfd-backup.yaml
oc get pods -n openshift-nfd        # note the restart counts
oc get nodes --show-labels | grep -c feature.node.kubernetes.io   # nodes with NFD labels
```

## 2. Generate the manifests from prod

Log in to prod with `oc`, then:

```bash
./export-prod.sh
```

It confirms the cluster, then overwrites the three files in `openshift-nfd/`.
If it reports no Subscription, NFD on prod was not installed through
OperatorHub and these OLM manifests do not apply.

Review the output:

- `git diff`: no `<PLACEHOLDER>` left, versions match prod.
- `oc kustomize openshift-nfd/` renders without errors.

If it reports NodeFeatureRules, they stay unmanaged. To bring them under Git,
export them by hand and add `NodeFeatureRule` to the AppProject whitelist.

## 3. Merge to main

Open a PR, get it reviewed, merge. Argo CD reads from `main`.

## 4. Give Argo CD access to the namespace

```bash
oc label namespace openshift-nfd argocd.argoproj.io/managed-by=openshift-gitops
```

## 5. Create the Application

Check `namespace`/`server` in `argocd-application.yaml` match your prod Argo CD
(on a hub cluster, set `server` to prod's API URL in both objects), then:

```bash
oc apply -f argocd-application.yaml
```

It shows **OutOfSync**. That is expected, because nothing has been synced yet.

## 6. Check the diff, then sync (in a change window)

In the Argo CD UI open `nfd-operator-prod` and click **App Diff**.

- Only expected change: `installPlanApproval: Automatic → Manual` (if prod was Automatic).
- Any other change (channel, startingCSV, NodeFeatureDiscovery spec): **stop**, fix Git to match prod.

Then click **Sync**.

## 7. Verify

```bash
oc get csv -n openshift-nfd          # same CSV, phase Succeeded
oc get pods -n openshift-nfd         # same restart counts, all Running
oc get subscription -n openshift-nfd -o jsonpath='{.items[0].spec.installPlanApproval}'   # Manual
oc get nodes --show-labels | grep -c feature.node.kubernetes.io   # same count as step 1
```

## 8. Later: enable auto-sync

After it has run stable for a while, uncomment `automated` in
`argocd-application.yaml` (keep `prune: false`) and re-apply.

## Upgrading from now on

1. Change `startingCSV` (and `channel` if needed) in `subscription.yaml`, PR, merge, sync.
2. Approve the InstallPlan OLM creates:
   ```bash
   oc get installplan -n openshift-nfd
   oc patch installplan <name> -n openshift-nfd --type merge -p '{"spec":{"approved":true}}'
   ```

## Rollback

Remove Argo CD's management without touching the operator:

```bash
oc delete application nfd-operator-prod -n openshift-gitops
```

The Application has no `resources-finalizer`, so this leaves every NFD object
in place and the node labels untouched. Never add that finalizer and then
delete the app.
