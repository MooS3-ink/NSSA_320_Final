# NSSA 320 Final — Monitoring and Incident Response Platform

**Group 3:** Nick Prokhorenko, Kevin McCarthy, Miller Swank, Jesse Saunders

## Overview

Two Ubuntu VMs run in Azure: a monitor VM responsible for observation and a client VM that serves as the monitored host. Both run Node Exporter, which exposes basic system metrics such as CPU and memory usage. Prometheus runs on the monitor VM and collects these metrics from both machines every 15 seconds, where Grafana then presents them on a single dashboard.

If the exporter on the client VM stops responding for one minute, Prometheus fires an alert, and an Ansible playbook then runs to restart the exporter and verify that its metrics are being collected again. The environment is provisioned with Terraform for the Azure resources and configured with Ansible for the software on the VMs, so it can be rebuilt from this repository at any time.

## Architecture

The infrastructure consists of two virtual machines in a private Azure network, along with the lab systems used to build and manage them. The monitor VM runs the monitoring software, while the client VM acts as a typical server being monitored by an administrator. In this scenario only the monitor VM has a public IP address, and the client VM can only be reached through it, keeping the monitored machine off the internet.

```mermaid
flowchart TD
    W[Team workstation] -->|Tailscale| R[RHEL control node]
    R -->|SSH| M[g3-monitor]
    R -.->|SSH via monitor| C[g3-client]
    S[Azure Cloud Shell: Terraform] -->|builds| Azure
    S --> B[Terraform remote state: private Blob container]
    subgraph Azure[Azure, Denmark East: VNet 10.30.0.0/16]
        M --> G[Grafana, loopback :3000]
        G --> P[Prometheus, loopback :9090]
        P --> N[Node Exporter :9100]
        P -->|TCP 9100| C
    end
```

**Monitoring:** Node Exporter runs on both VMs and publishes system metrics such as CPU and memory usage. Prometheus, on the monitor VM, collects those metrics every 15 seconds and stores them for seven days, and Grafana displays them on a dashboard.

**Alerting:** If the client VM stops answering for one minute, Prometheus fires the ***NodeExporterDown*** alert, and an Ansible playbook can then restart the exporter.

**Access:** Grafana and Prometheus listen only on the monitor VM, so they are viewed through SSH tunnels from the user's computer, by way of the RHEL control node. The client VM is reached by jumping through the monitor.

**Provisioning:** Terraform creates the Azure resources from Cloud Shell, and Ansible, run from the RHEL control node, installs and configures the monitoring software on the VMs.

## Prerequisites and Tool Versions

The project was implemented and validated using the following environment:

| Component | Version / Environment |
|---|---|
| Terraform | 1.17.0 |
| AzureRM provider | 4.81.0 |
| Ansible | Ansible Core 2.x |
| Ansible community.general collection | 8.6.0 |
| Python | Python 3 |
| Terraform execution environment | Azure Cloud Shell (Bash) |
| Ansible control node | RHEL 9 |
| Azure virtual machines | Ubuntu 22.04 LTS |
| Grafana | 13.3.2 |
| Prometheus | Ubuntu repository package |
| Node Exporter | Ubuntu repository package |

### Prerequisites

- Active Azure subscription with permission to create resources.
- Sufficient regional and VM-family compute quotas.
- Azure CLI authenticated through Microsoft Entra ID.
- RHEL or equivalent Linux Ansible control node.
- Git, Python 3, Ansible, OpenSSH, Bash, curl and jq.
- SSH connectivity from the control node to Azure.
- Tailscale or equivalent access to the reused RLES environment.

Verify the installed tool versions before deployment:

```bash
terraform version
az version
ansible --version
python3 --version
ansible-galaxy collection list
```

### Dashboard panels

The Grafana dashboard,contains three panels, which are described below:

| Panel | Description |
| --- | --- |
| Node Availability | Shows whether each VM is currently reporting metrics to Prometheus |
| CPU Utilization | Shows the percentage of CPU in use on each VM |
| Memory Utilization | Shows the percentage of memory in use on each VM |

## Repository layout

| Path | Purpose |
| --- | --- |
| ***terraform/*** | Azure infrastructure and remote-state backend |
| ***ansible/site.yml*** | Full deployment |
| ***ansible/recovery.yml*** | Restart Node Exporter on the client and verify it |
| ***ansible/group_vars/all.yml*** | Shared monitoring configuration |
| ***ansible/roles/common/*** | Baseline packages and UFW |
| ***ansible/roles/node_exporter/*** | Metrics exporter |
| ***ansible/roles/prometheus/*** | Scrape config and alert rules |
| ***ansible/roles/grafana/*** | Data source and dashboard |
| ***scripts/generate_inventory.py*** | Terraform outputs to Ansible inventory |
| ***tests/health_check.sh*** | Read-only platform health check |
| ***docs/evidence/*** | Logs and screenshots from deployment and testing |

## Configuration and Credential Setup

### SSH authentication

Generate a dedicated SSH key pair on the Ansible control node:

```bash
ssh-keygen -t ed25519 -f ~/.ssh/nssa320_g3
chmod 600 ~/.ssh/nssa320_g3
```

Only the public key is supplied to Terraform. The private key must
remain on the control node and must never be committed to Git.

### Terraform variables

Create a local `terraform/terraform.tfvars` file using the following
example. Replace all placeholder values before deployment.

```hcl
subscription_id = "YOUR_AZURE_SUBSCRIPTION_ID"
location = "denmarkeast"

resource_group_name = "rg-nssa320-g3"
admin_username = "azureadmin"

ssh_public_key = "YOUR_SSH_PUBLIC_KEY"

allowed_admin_cidrs = ["203.0.113.10/32"]

monitor_vm_size = "Standard_B2s"
client_vm_size = "Standard_B1ms"

monitor_disk_size = 64
client_disk_size = 32
```

The example IP address must be replaced with the authorized public
outbound IP address of the Ansible control node.

Additional network variables and their defaults are defined in
`terraform/variables.tf`.

## Terraform Backend Preparation

Terraform uses Azure Blob Storage for remote state management and
state locking. The backend must exist before Terraform initialization.

The original project backend was removed during final cleanup.
For a new deployment, create a separate resource group, a Standard LRS
storage account and a private Blob container.

The storage account must have a globally unique name. Update
`terraform/backend.tf` to match the new backend.

Configure Microsoft Entra authentication and grant the deployment
operator the Storage Blob Data Contributor role on the backend
storage account.

The backend configuration uses:

- A separate resource group.
- A private Blob container named `tfstate`.
- A dedicated Terraform state blob.
- Microsoft Entra ID authentication.
- Azure Blob leases for state locking.

Do not place storage account access keys or other credentials in
the backend configuration.

### Credential Protection

- Authenticate Azure CLI using an authorized Microsoft Entra account.
- Use SSH key authentication rather than VM passwords.
- Configure Grafana with a unique administrative password.
- Do not commit credentials, private keys, access tokens,
  Terraform state, saved plans or populated variable files.
- Review `ansible/group_vars/all.yml` and update environment-specific
  network settings before deployment.
- Store deployment-specific configuration locally.

## Accessing Grafana and Prometheus

Grafana and Prometheus listen only on the monitor VM, so they are reached through two chained SSH tunnels. The RHEL control node (***192.168.1.102***), reachable over Tailscale or RLES, carries the first tunnel, and the second runs on the user's own computer.

The first tunnel is started on the control node as the ***ansible*** user, which holds the Azure key and the ***g3-monitor*** alias, and it must be left running:

```bash
ssh -N -o ExitOnForwardFailure=yes \
  -L 127.0.0.1:3000:127.0.0.1:3000 \
  -L 127.0.0.1:9090:127.0.0.1:9090 g3-monitor
```

The second tunnel runs in a separate PowerShell or terminal window on the user's computer, using the ***student*** account on the control node. No output is expected after the password is entered, and the window must stay open for as long as access is needed:

```bash
ssh -N -o ExitOnForwardFailure=yes -L 3000:127.0.0.1:3000 -L 9090:127.0.0.1:9090 student@192.168.1.102
```
Grafana is then available at <u>http://localhost:3000/<u> and Prometheus at <u>http://localhost:9090/classic/graph<u>.

## Deploying and operating

The following commands are run on the RHEL control node from the ***ansible/*** directory:

```bash
ansible-galaxy collection install -r requirements.yml
ansible all -m ping
ansible-playbook site.yml --syntax-check
ansible-playbook site.yml
```

A second run of ***site.yml*** should report ***changed=0***, which confirms that the deployment is idempotent and that nothing was left half-finished.

Terraform is run from Azure Cloud Shell rather than the control node. State files, saved plans, ***.tfvars*** files, generated inventories and private keys must never be committed, and Terraform applies and Ansible changes should not be run at the same time.

## Ansible Inventory Generation

On the Ansible control node, clone the repository if necessary:

```bash
git clone https://github.com/MooS3-ink/NSSA_320_Final.git
cd NSSA_320_Final
```

Place the exported Terraform JSON file in the repository root
and generate the inventory:

```bash
python3 scripts/generate_inventory.py terraform-outputs.json
```

The script generates:

`ansible/inventory/generated.ini`

The generated inventory contains the monitor and client host groups,
VM addresses, administrative username, SSH key location and
ProxyJump configuration.

Configure the following SSH aliases in `~/.ssh/config`.
Replace the addresses with the actual Terraform outputs.

```sshconfig
Host g3-monitor
    HostName MONITOR_PUBLIC_IP
    User azureadmin
    IdentityFile ~/.ssh/nssa320_g3
    IdentitiesOnly yes

Host g3-client
    HostName CLIENT_PRIVATE_IP
    User azureadmin
    IdentityFile ~/.ssh/nssa320_g3
    IdentitiesOnly yes
    ProxyJump g3-monitor
```

Verify SSH connectivity:

```bash
ssh g3-monitor hostname
ssh g3-client hostname
```

The generated inventory and deployment-specific SSH configuration
must remain local and must not be committed.

## Incident Simulation and Recovery

Run the following commands from the repository root on the
Ansible control node.

```bash
./tests/health_check.sh

./tests/incident_test_selftest.sh

./tests/incident_test.sh --check

./tests/incident_test.sh --evidence
```

The incident test deliberately stops Node Exporter on the client VM,
waits for the Prometheus alert to fire, executes the Ansible recovery
playbook and verifies that monitoring resumes.

The expected outcome is:

1. Both monitored hosts are initially UP.
2. The client becomes DOWN after Node Exporter is stopped.
3. The NodeExporterDown alert enters the FIRING state.
4. Ansible restarts Node Exporter.
5. The client returns to UP and the alert clears.

The test should only be performed during an authorized test window.

Full deployment and validation evidence is available in
[docs/evidence/](docs/evidence/).

## Health check

***tests/health_check.sh*** is read-only. It verifies that the VMs and services are running, that all three Prometheus targets are healthy, and that the alert rule is loaded and not firing, and it exits with an error if any check fails.

```bash
./tests/health_check.sh | tee docs/evidence/health-check-$(date -u +%Y%m%dT%H%M%SZ).txt
```
## Infrastructure Cleanup

Run cleanup from the repository root in Azure Cloud Shell.

Ensure that all validation and demonstration activities are complete
and that all required evidence has been preserved.

### Terraform-managed resources

```bash
bash scripts/cleanup.sh --check
bash scripts/cleanup.sh --execute
```

The check mode validates the destruction plan without removing
resources. Execute mode requires explicit confirmation of the
project resource group.

After successful execution, verify the Terraform state and
project resource group:

```bash
cd terraform
terraform state list
az group exists --name rg-nssa320-g3
```

Terraform state should be empty and the project resource group
check should return false.

### Remote state backend

The remote state backend is managed separately from the ten
Terraform-managed resources.

After confirming that the Terraform state is empty, preserving
the required evidence and confirming that the backend contains no
unrelated resources, remove the backend group:

```bash
az group delete --name rg-nssa320-g3-tfstate --yes
```

Use the actual backend resource group name if it was changed.

### Final verification

```bash
az group exists --name rg-nssa320-g3
az group exists --name rg-nssa320-g3-tfstate
az resource list -o table
```

Both resource group checks should return false. No project-owned
resources should remain.

### Final Project Status

The ten Terraform-managed resources were successfully destroyed
on December 2, 2026 (December 3 UTC). The remaining remote state
backend was removed separately on December 3, 2026.

Final Azure CLI verification confirmed that no Azure resources
remained in the project subscription.

## Cost estimates
 
Due to regional pricing differences and subscription limitations,
a revised estimate was calculated using available East US reference
pricing, an estimated 19% regional adjustment for Denmark East,
and planning allowances for associated resources.

| Item | Basis | Estimated Cost |
|---|---|---:|
| Monitor compute (Standard_B2s) | 80 hours × $0.0416 × 1.19 | $3.96 |
| Client compute (Standard_B1ms) | Planning allowance for 80 hours | $4.86 |
| Virtual network | No base charge | $0.00 |
| Standard SSD OS disks | 32 GiB and 64 GiB, four-week allowance | $10.00 |
| Static public IP | Four-week allocation allowance | $5.00 |
| Remote state storage and network egress | Planning allowance | $2.00 |
| **Total** | | **$25.82** |

### Budget Comparison

| Metric | Amount |
|---|---:|
| Original proposal estimate | $22.83 |
| Budget target | $25.00 |
| Revised estimate | $25.82 |
| Difference from original estimate | +$2.99 |
| Difference from budget target | +$0.82 |
