#!/usr/bin/env bash
# NSSA 320 Group 3: run from Azure Cloud Shell (Bash).
set -Eeuo pipefail
umask 077

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
TF="$ROOT/terraform"
RG="rg-nssa320-g3"
BACKEND_RG="rg-nssa320-g3-tfstate"
SUB="ebca24af-48fc-4b67-970a-f27d28ea7c63"
MODE="${1:---check}"
[[ $# -le 1 && ( "$MODE" == --check || "$MODE" == --execute ) ]] || { echo "Usage: $0 [--check|--execute]" >&2; exit 2; }
for cmd in az terraform jq tee; do command -v "$cmd" >/dev/null || { echo "Missing: $cmd" >&2; exit 1; }; done
mkdir -p "$ROOT/docs/evidence"
LOG="$ROOT/docs/evidence/terraform-cleanup-${MODE#--}-$(date -u +%Y%m%dT%H%M%SZ).txt"

main() {
    local plan account group state expected actual remaining backend
    work="$(mktemp -d)"
    trap 'rm -rf -- "$work"' EXIT
    plan="$work/destroy.tfplan"
    echo "UTC start: $(date -u +%FT%TZ)"
    echo "Mode: $MODE; project group: $RG; state backend retained: $BACKEND_RG"
    account="$(az account show --query id -o tsv)"
    [[ "$account" == "$SUB" ]] || { echo "Wrong Azure subscription; stop."; return 1; }
    [[ -f "$TF/terraform.tfvars" ]] || { echo "Missing $TF/terraform.tfvars; restore approved deployment inputs first."; return 1; }
    terraform -chdir="$TF" init -input=false -no-color
    terraform -chdir="$TF" validate -no-color
    group="$(terraform -chdir="$TF" output -raw resource_group_name)"
    [[ "$group" == "$RG" ]] || { echo "Unexpected state resource group: $group"; return 1; }
    state="$(terraform -chdir="$TF" state list)"
    printf '%s\n' "$state"
    expected=$(printf '%s\n' 'azurerm_linux_virtual_machine.vm["client"]' 'azurerm_linux_virtual_machine.vm["monitor"]' 'azurerm_network_interface.vm["client"]' 'azurerm_network_interface.vm["monitor"]' azurerm_network_security_group.project azurerm_public_ip.monitor azurerm_resource_group.project azurerm_subnet.project azurerm_subnet_network_security_group_association.project azurerm_virtual_network.project | sort)
    actual=$(printf '%s\n' "$state" | sort)
    [[ "$actual" == "$expected" ]] || { echo "State differs from the expected 10 resources; review manually."; return 1; }
    echo "Azure resources currently in project group (review for unrelated resources):"
    az resource list --subscription "$SUB" -g "$RG" -o table
    # The resource group itself is managed by Terraform; do not delete unrelated resources.
    terraform -chdir="$TF" plan -destroy -input=false -no-color -lock-timeout=60s -out="$plan"
    terraform -chdir="$TF" show -json "$plan" > "$work/plan.json"
    jq -e --arg rg "$RG" --arg sub "$SUB" '
      [.resource_changes[] | select(.mode == "managed" and .change.actions != ["no-op"])] as $r |
      ($r | length == 10) and
      (all($r[]; .change.actions == ["delete"])) and
      (any($r[]; .address == "azurerm_resource_group.project" and .change.before.name == $rg and ((.change.before.id | ascii_downcase) == ("/subscriptions/" + $sub + "/resourcegroups/" + $rg | ascii_downcase))))
    ' "$work/plan.json" >/dev/null || { echo "Unexpected destroy plan; stop."; return 1; }
    echo "Verified: plan deletes exactly 10 managed resources in the expected state, including the project group."
    if [[ "$MODE" == --check ]]; then
        echo "CHECK ONLY: no resources deleted. UTC finish: $(date -u +%FT%TZ)"
        return 0
    fi
    echo "WARNING: irreversible project teardown. Capture all monitoring and incident evidence first."
    echo "Confirm the Azure resource list contains no unrelated resources; the state backend is not part of this plan."
    read -r -p "Type $RG to approve this saved destroy plan: " answer </dev/tty
    [[ "$answer" == "$RG" ]] || { echo "Cancelled; no resources deleted."; return 1; }
    terraform -chdir="$TF" apply -input=false -no-color -lock-timeout=60s "$plan"
    remaining="$(terraform -chdir="$TF" state list)"
    [[ -z "$remaining" ]] || { printf 'Remaining state:\n%s\n' "$remaining"; return 1; }
    [[ "$(az group exists --subscription "$SUB" -n "$RG")" == false ]] || { echo "Project group still exists; investigate."; return 1; }
    backend="$(az group exists --subscription "$SUB" -n "$BACKEND_RG")"
    [[ "$backend" == true ]] || { echo "State backend resource group not found; investigate."; return 1; }
    echo "PASS: Terraform state is empty; project group removed; backend group retained."
    echo "UTC finish: $(date -u +%FT%TZ)"
}
# Run in a subshell so errexit and the temporary-file cleanup remain effective.
(main) 2>&1 | tee "$LOG"
