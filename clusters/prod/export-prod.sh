#!/usr/bin/env bash
# Export the NFD operator objects that are running on PROD into the Git
# manifests in ./openshift-nfd/, so the first Argo CD sync is a no-op.
#
# READ-ONLY against the cluster: it only runs `oc get`. It overwrites
# openshift-nfd/subscription.yaml, openshift-nfd/operatorgroup.yaml and
# openshift-nfd/nfd-instance.yaml.
#
# Needs: oc (logged in to prod), jq, and one of: yq, python3 + PyYAML, ruby.
# Usage: ./export-prod.sh            (asks you to confirm the cluster)
#        ./export-prod.sh --yes      (no prompt)
set -euo pipefail

NS=openshift-nfd
DIR="$(cd "$(dirname "$0")" && pwd)/openshift-nfd"

for bin in oc jq; do
  command -v "$bin" >/dev/null || { echo "ERROR: $bin is not installed" >&2; exit 1; }
done

# JSON -> YAML converter: yq, else python3 + PyYAML, else ruby.
if command -v yq >/dev/null; then
  json2yaml() { yq -P -p json '.'; }
elif python3 -c 'import yaml' 2>/dev/null; then
  json2yaml() { python3 -c 'import sys,json,yaml; yaml.safe_dump(json.load(sys.stdin), sys.stdout, sort_keys=False, default_flow_style=False)'; }
elif command -v ruby >/dev/null; then
  json2yaml() { ruby -ryaml -rjson -e 'print JSON.parse(STDIN.read).to_yaml.sub(/\A---\n/, "")'; }
else
  echo "ERROR: need one of: yq, python3 with PyYAML, ruby" >&2; exit 1
fi

echo "Cluster: $(oc whoami --show-server)"
echo "User:    $(oc whoami)"
if [[ "${1:-}" != "--yes" ]]; then
  read -r -p "Export from THIS cluster (must be prod)? [y/N] " ok
  [[ "$ok" == "y" || "$ok" == "Y" ]] || { echo "Aborted."; exit 1; }
fi

# Remove fields the cluster sets at runtime.
STRIP='
  del(.status,
      .metadata.uid, .metadata.resourceVersion, .metadata.generation,
      .metadata.creationTimestamp, .metadata.managedFields, .metadata.selfLink,
      .metadata.ownerReferences, .metadata.finalizers)
  | if .metadata.annotations then
      .metadata.annotations |= with_entries(select(
        (.key != "kubectl.kubernetes.io/last-applied-configuration")
        and (.key | startswith("olm.") | not)))
      | if (.metadata.annotations | length) == 0 then del(.metadata.annotations) else . end
    else . end
'

to_yaml_docs() {  # reads a JSON array on stdin, writes multi-document YAML
  jq -c '.[]' | while read -r obj; do
    echo "---"
    echo "$obj" | json2yaml
  done
}

# --- Install method check -----------------------------------------------------
SUBS_JSON="$(oc get subscriptions.operators.coreos.com -n "$NS" -o json)"
SUB_COUNT="$(jq '.items | length' <<<"$SUBS_JSON")"
if [[ "$SUB_COUNT" -eq 0 ]]; then
  echo "ERROR: no OLM Subscription in $NS." >&2
  echo "NFD is either not installed in $NS or was installed with Helm/YAML." >&2
  echo "Check with: oc get csv -A | grep -i nfd   and   helm list -A" >&2
  exit 1
elif [[ "$SUB_COUNT" -gt 1 ]]; then
  echo "ERROR: $SUB_COUNT Subscriptions in $NS; expected 1. Review them by hand." >&2
  exit 1
fi

# --- Subscription -------------------------------------------------------------
# Rebuilt from the live object. installPlanApproval is forced to Manual so prod
# never auto-upgrades; startingCSV pins the version that is installed now.
{
  echo "# Exported from prod by export-prod.sh on $(date -u +%Y-%m-%dT%H:%M:%SZ). Review before committing."
  jq '.items[0] | [{
        apiVersion: "operators.coreos.com/v1alpha1",
        kind: "Subscription",
        metadata: { name: .metadata.name, namespace: .metadata.namespace },
        spec: ({
          name: .spec.name,
          channel: .spec.channel,
          source: .spec.source,
          sourceNamespace: .spec.sourceNamespace,
          installPlanApproval: "Manual",
          startingCSV: (.status.installedCSV // .status.currentCSV // .spec.startingCSV)
        } + (if .spec.config then { config: .spec.config } else {} end))
      }]' <<<"$SUBS_JSON" | to_yaml_docs
} > "$DIR/subscription.yaml"

LIVE_APPROVAL="$(jq -r '.items[0].spec.installPlanApproval // "Automatic"' <<<"$SUBS_JSON")"
if [[ "$LIVE_APPROVAL" != "Manual" ]]; then
  echo "NOTE: prod Subscription is installPlanApproval=$LIVE_APPROVAL; Git sets Manual."
  echo "      This is the only intended change on first sync (it stops automatic upgrades)."
fi

# --- OperatorGroup ------------------------------------------------------------
OG_JSON="$(oc get operatorgroups.operators.coreos.com -n "$NS" -o json)"
OG_COUNT="$(jq '.items | length' <<<"$OG_JSON")"
[[ "$OG_COUNT" -eq 1 ]] || { echo "ERROR: expected 1 OperatorGroup in $NS, found $OG_COUNT." >&2; exit 1; }
{
  echo "# Exported from prod by export-prod.sh on $(date -u +%Y-%m-%dT%H:%M:%SZ). Review before committing."
  jq "[.items[] | $STRIP | del(.metadata.labels) | del(.spec.upgradeStrategy)]" <<<"$OG_JSON" | to_yaml_docs
} > "$DIR/operatorgroup.yaml"

# --- NodeFeatureDiscovery instance(s) -----------------------------------------
# Only the NodeFeatureDiscovery CR. The NFD CSV also owns NodeFeature objects,
# but nfd-worker generates those per node at runtime, so they never go in Git.
NFD_JSON="$(oc get nodefeaturediscoveries.nfd.openshift.io -n "$NS" -o json)"
NFD_COUNT="$(jq '.items | length' <<<"$NFD_JSON")"
[[ "$NFD_COUNT" -ge 1 ]] || { echo "ERROR: no NodeFeatureDiscovery instance in $NS." >&2; exit 1; }
{
  echo "# Exported from prod by export-prod.sh on $(date -u +%Y-%m-%dT%H:%M:%SZ). Review before committing."
  echo "# Source CSV: $(jq -r '.items[0].status.installedCSV' <<<"$SUBS_JSON")"
  jq "[.items[] | $STRIP]" <<<"$NFD_JSON" | to_yaml_docs
} > "$DIR/nfd-instance.yaml"

# --- NodeFeatureRules: report only --------------------------------------------
# Custom labeling rules, if prod has any. Not exported: they are outside the
# AppProject whitelist. Add them on purpose if you want Git to manage them.
NFR_COUNT="$(oc get nodefeaturerules.nfd.openshift.io -A -o json 2>/dev/null | jq '.items | length' || echo 0)"
if [[ "$NFR_COUNT" -gt 0 ]]; then
  echo "NOTE: prod has $NFR_COUNT NodeFeatureRule(s). They are NOT exported; see README."
fi

echo
echo "Written:"
echo "  $DIR/subscription.yaml"
echo "  $DIR/operatorgroup.yaml"
echo "  $DIR/nfd-instance.yaml  ($NFD_COUNT NodeFeatureDiscovery)"
echo
echo "Next: review with 'git diff', then 'oc kustomize $DIR' to check it renders."
