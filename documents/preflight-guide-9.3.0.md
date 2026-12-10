# Preflight Guide for InfoScale Upgrade and Fresh Install

Run preflight checks before an InfoScale upgrade or fresh installation to find potential issues early and prevent unexpected disruption during maintenance.

## Contents

- [Downloading the preflight tool](#downloading-the-preflight-tool)
- [Directory structure](#directory-structure)
- [Command options](#command-options)
- [Upgrade compatibility matrix](#upgrade-compatibility-matrix)
- [Fresh install](#fresh-install)
- [Upgrade](#upgrade)

---

## Downloading the preflight tool

The preflight tool is available at:

<[https://github.com/Arctera/infoscale-kubernetes-enterprise/tree/IKE-9.3.0/scripts/preflight-9.3.0](https://github.com/Arctera/infoscale-kubernetes-enterprise/tree/IKE-9.3.0/scripts/preflight-9.3.0)>

Choose the option that best fits your environment. This is a public repository, so no token or authentication is required.

### Option 1: Bundled with the InfoScale tools package

If you have the InfoScale tools package, the preflight tool is already included. Go to the preflight directory:

```bash
cd /infoscale-tools-v<version>/preflight
```

No additional download is needed.

### Option 2: Download with curl or wget

Download the repository as a ZIP archive and extract only the preflight directory. Git is not required.

**Using curl:**

```bash
curl -fsSL https://github.com/Arctera/infoscale-kubernetes-enterprise/archive/refs/heads/IKE-9.3.0.zip \
  -o infoscale-ike.zip
unzip infoscale-ike.zip "infoscale-kubernetes-enterprise-IKE-9.3.0/scripts/preflight-9.3.0/*" -d .
mv infoscale-kubernetes-enterprise-IKE-9.3.0/scripts/preflight-9.3.0 ./preflight
rm -rf infoscale-ike.zip infoscale-kubernetes-enterprise-IKE-9.3.0
cd preflight
chmod +x preflight-cli.sh
```

**Using wget:**

```bash
wget -q https://github.com/Arctera/infoscale-kubernetes-enterprise/archive/refs/heads/IKE-9.3.0.zip \
  -O infoscale-ike.zip
unzip infoscale-ike.zip "infoscale-kubernetes-enterprise-IKE-9.3.0/scripts/preflight-9.3.0/*" -d .
mv infoscale-kubernetes-enterprise-IKE-9.3.0/scripts/preflight-9.3.0 ./preflight
rm -rf infoscale-ike.zip infoscale-kubernetes-enterprise-IKE-9.3.0
cd preflight
chmod +x preflight-cli.sh
```

### Option 3: Air-gapped or no internet access

If the target machine has no internet access:

1. On an internet-connected machine, use Option 1 or Option 2 to get the `preflight/` directory.
2. Transfer it to the target machine with SCP, USB, or your internal file transfer method.
3. Make the script executable, as shown below.

### Make the script executable

After you download the tool, make sure the script has execute permission:

```bash
chmod +x preflight-cli.sh
```

---

## Directory structure

```
preflight/
├── preflight-cli.sh
├── lib/
│   ├── utils.sh
│   ├── cr_utils.sh
│   └── data/
│       ├── upgrade_paths.json
│       └── document_links.json
└── preflight-rules/
    ├── 01-platform.sh
    ├── 02-ike-versions.sh
    ├── 03-sourceclust.sh
    └── 04-workload-sanity.sh
```

---

## Command options

```bash
./preflight-cli.sh [OPTIONS]
```

| Option | Description |
|---|---|
| `--type <type>` | Type of operation: `upgrade` or `fresh-install` (default: `upgrade`). If omitted, an interactive prompt is shown. |
| `--target-ike <version>` | Target IKE version. Required for both upgrade and fresh-install. Prompts if omitted. |
| `--target-ocp <version>` | Target OCP version. Optional, and only used in upgrade mode. |
| `--rule`, `--rules <list>` | Run only the selected rules, comma-separated. Accepts rule names (with or without `.sh`) and rule numbers. If omitted and stdin is interactive, a prompt is shown. |
| `--all` | Run all applicable rules and skip the interactive rule prompt. |
| `-v`, `--verbose` | Also print detailed per-disk and per-pod diagnostics to the console. Full detail is always written to `preflight-internal.log`. |
| `-h`, `--help` | Show the help message. |

**Select specific rules by name or number:**

```bash
./preflight-cli.sh --type upgrade --target-ike 9.3.0 --rule 01-platform,03-sourceclust
./preflight-cli.sh --type upgrade --target-ike 9.3.0 --rule 1,3
```

---

## Upgrade compatibility matrix

Download the latest upgrade compatibility matrix before each run.

**Using curl:**

```bash
curl -fsSL \
  https://raw.githubusercontent.com/Arctera/infoscale-kubernetes-enterprise/main/data/upgrade_paths.json \
  -o ./lib/data/upgrade_paths.json
```

**Using wget:**

```bash
wget -q -O ./lib/data/upgrade_paths.json \
  https://raw.githubusercontent.com/Arctera/infoscale-kubernetes-enterprise/main/data/upgrade_paths.json
```

No internet access? Download the file on an internet-connected machine and copy it to `lib/data/upgrade_paths.json` before you run the preflight check.

> **Note:** The preflight CLI also refreshes this matrix automatically at startup from the same URL. If the download fails, it falls back to the bundled local `lib/data/upgrade_paths.json`.

> **Note:** The preflight CLI checks OCP compatibility from `upgrade_paths.json` as version ranges (for each OCP minor: a maximum supported patch, plus explicit exceptions). It may accept newer patch releases than the ones listed in the matrix. Always check the official InfoScale support matrix for the definitive qualified versions.

---

## Fresh install

Run preflight before a fresh InfoScale installation to confirm that the platform meets all prerequisites. Only `01-platform.sh` runs in fresh install mode. Upgrade-specific rules are skipped automatically.

### Running fresh install preflight

Go to the preflight directory and run:

```bash
./preflight-cli.sh --type fresh-install --target-ike 9.3.0
```

Add `-v` to also print the detailed per-disk and per-pod diagnostics on the console:

```bash
./preflight-cli.sh --type fresh-install --target-ike 9.3.0 -v
```

Interactive mode is also available. Run `./preflight-cli.sh` without flags and select **2) Fresh Install** when prompted.

### Example output

```
[root@bastion preflight-9.3.0]# ./preflight-cli.sh --type fresh-install --target-ike 9.3.0
[INFO]  Verifying required CLI dependencies...
[INFO]  All dependencies verified successfully.
[INFO]  Refreshed upgrade_paths.json from https://raw.githubusercontent.com/Arctera/infoscale-kubernetes-enterprise/main/data/upgrade_paths.json.
[INFO]  ==============================================================
[INFO]   Preflight Check - Wed Aug 19 17:18:27 IST 2026
[INFO]   Installation Type : fresh-install
[INFO]   Target OCP        :
[INFO]   Target Infoscale  : 9.3.0
[INFO]  ==============================================================
[INFO]  Using rules from /root/preflight/infoscale-kubernetes-enterprise-IKE-9.3.0/scripts/preflight-9.3.0/preflight-rules
[INFO]   Selected rules    : 01-platform (default for fresh-install)
[INFO]  Loading rule: 01-platform.sh
[INFO]  [Platform] Running configuration phase...
[INFO]  [Platform] Current OCP version detected: 4.22.6
[INFO]  [Platform] Configuration phase completed successfully.
[INFO]  Skipping rule (mode/selection filter): 02-ike-versions.sh
[INFO]  Skipping rule (mode/selection filter): 03-sourceclust.sh
[INFO]  Skipping rule (mode/selection filter): 04-workload-sanity.sh
[INFO]  Executing: 01-platform.sh
-----------------------------------------------------------------------------------------------------
[Platform]
-----------------------------------------------------------------------------------------------------
[INFO]  [Platform] Executing platform validation checks...
[INFO]  [Platform] Fresh install mode: skipping InfoScale Cluster resource presence check
[INFO]  [Platform] Evaluating fresh-install prerequisites...
[WARN]  [Platform] IKE version 9.3.0 is already installed on this cluster.
[WARN]  [Platform] Installed IKE is already at latest available version (9.3.0).
[WARN]  [Platform] Fresh-install mode selected, so compatibility check is skipped for existing installation.
[INFO]  [Platform] Skipping OCP version alignment check (no target OCP provided)
[INFO]  [Platform] Skipping target OCP support check (no target OCP provided)
[INFO]  [Platform] Checking ClusterOperator health...
[INFO]  [Platform] All ClusterOperators are healthy and stable.
[INFO]  [Platform] Checking kubelet config status...
[INFO]  [Platform] Kubelet rollout for inhibitor (shutdown/delay) is completed on node worker-1.example.com.
[INFO]  [Platform] Kubelet rollout for inhibitor (shutdown/delay) is completed on node worker-2.example.com.
[INFO]  [Platform] Kubelet rollout for inhibitor (shutdown/delay) is completed on node worker-3.example.com.
[INFO]  [Platform] Kubelet rollout for inhibitor (shutdown/delay) is completed on node worker-4.example.com.
[INFO]  [Platform] Kubelet rollout for inhibitor (shutdown/delay) is completed on node worker-5.example.com.
[INFO]  [Platform] Expected kubelet config is applied and rolled out.
[INFO]  [Platform] Checking NTP sync status on worker nodes...
[INFO]  [Platform] worker-1.example.com: NTP is synced (Leap status Normal)
[INFO]  [Platform] worker-2.example.com: NTP is synced (Leap status Normal)
[INFO]  [Platform] worker-3.example.com: NTP is synced (Leap status Normal)
[INFO]  [Platform] worker-4.example.com: NTP is synced (Leap status Normal)
[INFO]  [Platform] worker-5.example.com: NTP is synced (Leap status Normal)
[INFO]  [Platform] Checking allowed image registries...
[INFO]  [Platform] All expected registries are configured correctly.
[INFO]  [Platform] All platform checks passed successfully.

========== PRE-FLIGHT SUMMARY ==========
01-platform.sh : All checks passed
========================================
[INFO]  All output saved to: /root/preflight/infoscale-kubernetes-enterprise-IKE-9.3.0/scripts/preflight-9.3.0/logs/preflight-20260819-171827/preflight.log
[INFO]  VxREST logs saved to: /root/preflight/infoscale-kubernetes-enterprise-IKE-9.3.0/scripts/preflight-9.3.0/logs/preflight-20260819-171827/consolidated_vxrest_logs.log
[INFO]  Run log directory: /root/preflight/infoscale-kubernetes-enterprise-IKE-9.3.0/scripts/preflight-9.3.0/logs/preflight-20260819-171827
[INFO]  Run log archive : /root/preflight/infoscale-kubernetes-enterprise-IKE-9.3.0/scripts/preflight-9.3.0/logs/preflight-20260819-171827.zip
```

### Log save location

Each run creates a timestamped directory under `logs/` in the preflight directory, plus an archive of it:

```
preflight/logs/
├── preflight-YYYYMMDD-HHMMSS/
│   ├── preflight.log
│   ├── preflight-internal.log
│   ├── consolidated_vxrest_logs.log
│   └── manifests/
│       ├── nodes.{json,txt,yaml}
│       ├── pods.{json,txt,yaml}
│       ├── pvc.{json,txt,yaml}
│       ├── pv.{json,txt,yaml}
│       └── ... (deployment, replicaset, statefulset, daemonset, job, priorityclass,
│               storageclass, volumesnapshots, vm, vmi, dv)
└── preflight-YYYYMMDD-HHMMSS.zip      (or preflight-YYYYMMDD-HHMMSS.tar.gz)
```

| File | Contents |
|---|---|
| `preflight.log` | Full run output with all checks |
| `preflight-internal.log` | Detailed per-disk and per-pod diagnostics. Always written, and printed to the console only with `-v`. |
| `consolidated_vxrest_logs.log` | VxREST API logs collected from SDS pods |
| `manifests/` | Snapshots of cluster resources (`.json`, `.txt`, and `.yaml` for each resource type), collected by `04-workload-sanity.sh` in upgrade mode |
| Archive | Compressed copy of the run directory: `.zip` if the `zip` command is installed, otherwise `.tar.gz` |

**To search the log for errors:**

```bash
grep -E "\[ERROR\]|\[WARN\]" /infoscale-tools-v9.3.0/preflight/logs/preflight-YYYYMMDD-HHMMSS/preflight.log
```

For per-disk and per-pod detail, check `preflight-internal.log` in the same directory, or re-run with `-v`.

### Common findings and remediation (fresh install)

All findings in fresh install mode come from `01-platform.sh`. The same platform findings apply during an upgrade. See the upgrade section for additional upgrade-specific guidance.

| Finding | Example output | Remediation |
|---|---|---|
| IKE version not supported on the current OCP | `[ERROR] [Platform] IKE version 9.3.0 is NOT supported on current OCP 4.15.x for fresh install` | Upgrade OCP to a version that supports the target IKE release. See the InfoScale support matrix. |
| ClusterOperator unavailable or degraded | `[ERROR] [Platform] Unavailable ClusterOperators:` followed by a list, or `[ERROR] [Platform] Degraded ClusterOperators:` followed by a list | Investigate with `oc get co <name>` and `oc describe co <name>`. Resolve before you continue. |
| Kubelet inhibitor config not applied, or rollout not visible on workers | `[ERROR] [Platform] Expected kubelet config is not applied.` or `[ERROR] [Platform] Kubelet config reports Success, but rollout is not visible on worker node.` | Apply the required kubelet configuration (`shutdownGracePeriod: 15m`, `shutdownGracePeriodCriticalPods: 5m`). Wait for the MachineConfig rollout to finish on all worker nodes. See the Prerequisites section of the *InfoScale for Kubernetes 9.3.0 Administrator's Guide*. |
| NTP not synced on a worker node | `[WARN] [Platform] <node>: NTP may not be synced` | Check the chrony or NTP configuration with `chronyc tracking`. Make sure the node can reach its NTP source. |
| Expected registries missing | `[WARN] [Platform] Missing expected registries:` followed by a list | Configure the missing registries. |

### Pre-install checklist

Before you start a fresh install, confirm each item:

- [ ] Platform checks passed (`01-platform.sh`)
- [ ] All ClusterOperators are healthy and stable
- [ ] Kubelet inhibitor config applied, and its rollout visible on all worker nodes
- [ ] NTP synchronized across all worker nodes
- [ ] Required image registries are accessible

If all items are confirmed, proceed with the fresh install. If any item is unresolved, fix it first, then rerun preflight.

---

## Upgrade

Run preflight before you upgrade InfoScale to find risks across all four rule areas.

| Rule file | What it checks |
|---|---|
| `01-platform.sh` | Cluster health, kubelet, NTP, registries |
| `02-ike-versions.sh` | Upgrade compatibility matrix |
| `03-sourceclust.sh` | Source InfoScale cluster health: split brain, disk, diskgroup, and volume health, snapshot associations, fencing |
| `04-workload-sanity.sh` | Workload and PVC readiness |

### Running upgrade preflight

Go to the preflight directory and run:

```bash
./preflight-cli.sh --type upgrade --target-ike 9.3.0 --target-ocp 4.20.23 --all
```

`--all` runs all applicable rules. It is recommended for a full pre-upgrade check.

Add `-v` to also print the detailed per-disk and per-pod diagnostics on the console:

```bash
./preflight-cli.sh --type upgrade --target-ike 9.3.0 --target-ocp 4.20.23 --all -v
```

Interactive mode is also available. Run `./preflight-cli.sh` without flags and select **1) Upgrade** when prompted.

### Example output: all checks pass

```
[root@bastion preflight-9.3.0]# ./preflight-cli.sh --type upgrade --target-ike 9.3.0 --target-ocp 4.22.8 --all
[INFO]  Verifying required CLI dependencies...
[INFO]  All dependencies verified successfully.
curl: (28) Connection timed out after 5000 milliseconds
[WARN]  Failed to download upgrade_paths.json from https://raw.githubusercontent.com/Arctera/infoscale-kubernetes-enterprise/main/data/upgrade_paths.json; using existing local file.
[INFO]  ==============================================================
[INFO]   Preflight Check - Wed Aug 19 17:11:34 IST 2026
[INFO]   Installation Type : upgrade
[INFO]   Target OCP        : 4.22.8
[INFO]   Target Infoscale  : 9.3.0
[INFO]  ==============================================================
[INFO]  Using rules from /root/preflight/infoscale-kubernetes-enterprise-IKE-9.3.0/scripts/preflight-9.3.0/preflight-rules
[INFO]   Selected rules    : all applicable rules
[INFO]  Loading rule: 01-platform.sh
[INFO]  [Platform] Running configuration phase...
[INFO]  [Platform] Current OCP version detected: 4.22.6
[INFO]  [Platform] Configuration phase completed successfully.
[INFO]  Loading rule: 02-ike-versions.sh
[INFO]  [IKE & OCP Upgrade Compatibility] Configuration successful
[INFO]  Loading rule: 03-sourceclust.sh
[INFO]  [IKE Source Cluster Health] InfoScale Cluster resource found.
[INFO]  [IKE Source Cluster Health] Configuration successful
[INFO]  Loading rule: 04-workload-sanity.sh
[INFO]  [Workload Sanity] Configuration successful
[INFO]  Executing: 01-platform.sh
-----------------------------------------------------------------------------------------------------
[Platform]
-----------------------------------------------------------------------------------------------------
[INFO]  [Platform] Executing platform validation checks...
[INFO]  [Platform] InfoScale Cluster resource is found
[INFO]  [Platform] Skipping fresh install compatibility check (upgrade mode)
[INFO]  [Platform] Detected OCP version 4.22.6; upgrade target is 4.22.8.
[INFO]  [Platform] Cluster already at requested IKE version (9.3.0).
[INFO]  [Platform] Target OCP version 4.22.8 is offered by oc adm upgrade.
[INFO]  [Platform] Checking ClusterOperator health...
[INFO]  [Platform] All ClusterOperators are healthy and stable.
[INFO]  [Platform] Checking kubelet config status...
[INFO]  [Platform] Kubelet rollout for inhibitor (shutdown/delay) is completed on node worker-1.eng.internal.
[INFO]  [Platform] Kubelet rollout for inhibitor (shutdown/delay) is completed on node worker-2.eng.internal.
[INFO]  [Platform] Kubelet rollout for inhibitor (shutdown/delay) is completed on node worker-3.eng.internal.
[INFO]  [Platform] Kubelet rollout for inhibitor (shutdown/delay) is completed on node worker-4.eng.internal.
[INFO]  [Platform] Kubelet rollout for inhibitor (shutdown/delay) is completed on node worker-5.eng.internal.
[INFO]  [Platform] Expected kubelet config is applied and rolled out.
[INFO]  [Platform] Checking NTP sync status on worker nodes...
[INFO]  [Platform] worker-1.eng.internal: NTP is synced (Leap status Normal)
[INFO]  [Platform] worker-2.eng.internal: NTP is synced (Leap status Normal)
[INFO]  [Platform] worker-3.eng.internal: NTP is synced (Leap status Normal)
[INFO]  [Platform] worker-4.eng.internal: NTP is synced (Leap status Normal)
[INFO]  [Platform] worker-5.eng.internal: NTP is synced (Leap status Normal)
[INFO]  [Platform] Checking allowed image registries...
[INFO]  [Platform] All expected registries are configured correctly.
[INFO]  [Platform] All platform checks passed successfully.
[INFO]  Executing: 02-ike-versions.sh
-----------------------------------------------------------------------------------------------------
[IKE & OCP Upgrade Compatibility]
-----------------------------------------------------------------------------------------------------
[INFO]  [IKE & OCP Upgrade Compatibility] Running upgrade compatibility checks
[INFO]  [IKE & OCP Upgrade Compatibility] Validating OCP and IKE upgrade compatibility
[INFO]  [IKE & OCP Upgrade Compatibility] IKE 9.3.0 is supported on OCP 4.22.8
[WARN]  [IKE & OCP Upgrade Compatibility] Current IKE version (9.3.0) is the same as target version (9.3.0). No IKE upgrade required.
[INFO]  [IKE & OCP Upgrade Compatibility] All upgrade compatibility checks passed
[INFO]  Executing: 03-sourceclust.sh
-----------------------------------------------------------------------------------------------------
[IKE Source Cluster Health]
-----------------------------------------------------------------------------------------------------
[INFO]  [IKE Source Cluster Health] InfoScale Cluster resource has been found going ahead with further checks
[INFO]  [IKE Source Cluster Health] Checking InfoScale Cluster resource status
----------------------------------------
[INFO]  [IKE Source Cluster Health] Namespace: infoscale-vtas
[INFO]  [IKE Source Cluster Health] Name    : kubeburner
[INFO]  [IKE Source Cluster Health] Version : 9.3.0
[INFO]  [IKE Source Cluster Health] State   : Running
[INFO]  [IKE Source Cluster Health] Status  : Healthy
[INFO]  [IKE Source Cluster Health] Cluster State  : Healthy
[INFO]  [IKE Source Cluster Health] Diskgroup      : imported
[INFO]  [IKE Source Cluster Health] Shared Storage : true
[INFO]  [IKE Source Cluster Health] Checking node join status
----------------------------------------
[INFO]  [IKE Source Cluster Health] Node worker-5.eng.internal joined
[INFO]  [IKE Source Cluster Health] Node worker-4.eng.internal joined
[INFO]  [IKE Source Cluster Health] Node worker-2.eng.internal joined
[INFO]  [IKE Source Cluster Health] Node worker-1.eng.internal joined
[INFO]  [IKE Source Cluster Health] Node worker-3.eng.internal joined
[INFO]  [IKE Source Cluster Health] Checking spec/status consistency for fencing devices
----------------------------------------
[INFO]  [IKE Source Cluster Health] infoscale-vtas/kubeburner: fencing path '/dev/disk/by-path/pci-0000:3b:00.1-fc-0x201bd039eabae0fc-lun-4' resolved to 'sdr' and is in coordinator DG on node worker-3.eng.internal
[INFO]  [IKE Source Cluster Health] Spec and status are consistent for fencing devices
[INFO]  [IKE Source Cluster Health] Checking InfoScale Volumes/Disks/Diskgroup health inside SDS pods
----------------------------------------
[INFO]  [IKE Source Cluster Health] InfoScale Pod infoscale-sds-21432-db5bd5283e0cd0ef-2hwf7 on node worker-2.eng.internal has status Running
[INFO]  [IKE Source Cluster Health] Diskgroup is imported in pod infoscale-sds-21432-db5bd5283e0cd0ef-2hwf7
[INFO]  [IKE Source Cluster Health] All volumes are enabled/active in pod infoscale-sds-21432-db5bd5283e0cd0ef-2hwf7
[INFO]  [IKE Source Cluster Health] No active VxVM tasks in pod infoscale-sds-21432-db5bd5283e0cd0ef-2hwf7
[INFO]  [IKE Source Cluster Health] No snapres->snap child/parent associations detected in pod infoscale-sds-21432-db5bd5283e0cd0ef-2hwf7 on node worker-2.eng.internal
[INFO]  [IKE Source Cluster Health] All disks are good inside pod infoscale-sds-21432-db5bd5283e0cd0ef-2hwf7
[INFO]  [IKE Source Cluster Health] Checking for split brain condition
[INFO]  [IKE Source Cluster Health] Using InfoScaleCluster 'kubeburner' for pod infoscale-sds-21432-db5bd5283e0cd0ef-2hwf7 on node worker-2.eng.internal; expected node count = 5
[INFO]  [IKE Source Cluster Health] Disk infoscal0_11: All nodes properly registered with known names (keys=10, nodes=5)
[INFO]  [IKE Source Cluster Health] Capturing VxREST logs from pod infoscale-sds-21432-db5bd5283e0cd0ef-2hwf7
... (per-pod checks repeat for each SDS pod) ...
[INFO]  [IKE Source Cluster Health] All IKE cluster health  checks passed
[INFO]  Executing: 04-workload-sanity.sh
-----------------------------------------------------------------------------------------------------
[Workload Sanity]
-----------------------------------------------------------------------------------------------------
[INFO]  [Workload Sanity] Collecting manifest snapshots and get output under /root/preflight/infoscale-kubernetes-enterprise-IKE-9.3.0/scripts/preflight-9.3.0/logs/preflight-20260819-171128/manifests
[INFO]  [Workload Sanity] Collecting workload distribution info...
[INFO]  [Workload Sanity] Checking PVC status across all namespaces...
[INFO]  [Workload Sanity] Checking workloads using InfoScale CSI with priority higher than CSI node
[INFO]  [Workload Sanity] No workloads were found that can block InfoScale CSI node eviction.
[INFO]  [Workload Sanity] Checking image-registry deployment PVC backing...
[INFO]  [Workload Sanity] image-registry deployment not found or no PVC attached; assuming already scaled down or non-PVC configuration
[INFO]  [Workload Sanity] Checking pods for blocking states (Pending/ContainerCreating/CrashLoopBackOff)...
[INFO]  [Workload Sanity] Checking for Failed Virtual Machine Instances...
[INFO]  [Workload Sanity] Checking Infoscale PVC-backed VMs for RWX & LiveMigratable...
[INFO]  [Workload Sanity] Checking VirtualMachines workloads for hostPath-backed storage, node-affined placement, and anti-affinity...
[INFO]  [Workload Sanity] Checking Kubernetes workloads for single-node affinity or placement locks...
[INFO]  [Workload Sanity] All workloads have multi-node availability

========== PRE-FLIGHT SUMMARY ==========
04-workload-sanity.sh : All checks passed
03-sourceclust.sh : All checks passed
01-platform.sh : All checks passed
02-ike-versions.sh : All checks passed
========================================
[INFO]  All output saved to: /root/preflight/infoscale-kubernetes-enterprise-IKE-9.3.0/scripts/preflight-9.3.0/logs/preflight-20260819-171128/preflight.log
[INFO]  VxREST logs saved to: /root/preflight/infoscale-kubernetes-enterprise-IKE-9.3.0/scripts/preflight-9.3.0/logs/preflight-20260819-171128/consolidated_vxrest_logs.log
[INFO]  Run log directory: /root/preflight/infoscale-kubernetes-enterprise-IKE-9.3.0/scripts/preflight-9.3.0/logs/preflight-20260819-171128
[INFO]  Run log archive : /root/preflight/infoscale-kubernetes-enterprise-IKE-9.3.0/scripts/preflight-9.3.0/logs/preflight-20260819-171128.zip
```

> **Note:** The `curl: (28) Connection timed out` and `Failed to download upgrade_paths.json` lines are harmless. When the CLI cannot reach GitHub (for example on air-gapped or restricted networks), it falls back to the bundled local matrix.

### Example output: workloads flagged (single-node-bound detection)

When a workload cannot survive a node drain or reboot, `04-workload-sanity.sh` lists it in a table with the issue and the recommended fix. The rule then reports `Some checks failed`. The run below flags every single-node-bound workload: `nodeName` pins, single-node `nodeSelector` or `nodeAffinity`, required pod anti-affinity, InfoScale RWO-backed single replicas, Jobs on InfoScale CSI, and KubeVirt hotplug-disk attachment pods. Workloads with a real failover path (multi-node selectors, DaemonSets, RWX or live-migratable VMs) are not flagged.

```
[INFO]  [Workload Sanity] Checking pods for blocking states (Pending/ContainerCreating/CrashLoopBackOff)...
[ERROR] [Workload Sanity] Found blocking pods (Pending/ContainerCreating/CrashLoopBackOff) or InfoScale CSI-backed pods (see table).
[INFO]  [Workload Sanity] Checking for Failed Virtual Machine Instances...
[INFO]  [Workload Sanity] Checking Infoscale PVC-backed VMs for RWX & LiveMigratable...
[INFO]  [Workload Sanity] Checking non-InfoScale PVC-backed VMs for RWX & LiveMigratable (RWO VMs are non-live-migratable)...
[INFO]  [Workload Sanity] Checking VirtualMachines workloads for hostPath-backed storage, node-affined placement, and anti-affinity...
[INFO]  [Workload Sanity] Checking Kubernetes workloads for single-node affinity or placement locks...
[WARN]  [Workload Sanity] Workload risks detected — resolve all issues before proceeding with upgrade.
[WARN]  [Workload Sanity] The table below lists each affected workload, the issue found, and the recommended fix.
NAMESPACE  WORKLOAD         TYPE        ISSUE                                                                       REMEDIATION
ike-dbvm   hp-volume-47lcs  pod         ERROR: InfoScale CSI-backed KubeVirt hotplug-disk pod detected (attachment pod for a VM's hotplugged disk). For an InfoScale-only upgrade, the owning VM must be powered off before the upgrade.   Power off the owning VM before the InfoScale upgrade, then power it back on afterward
ike-dbvm   hp-volume-6pxk2  pod         ERROR: InfoScale CSI-backed KubeVirt hotplug-disk pod detected (attachment pod for a VM's hotplugged disk). For an InfoScale-only upgrade, the owning VM must be powered off before the upgrade.   Power off the owning VM before the InfoScale upgrade, then power it back on afterward
...  (one hotplug-disk attachment pod per hotplugged VM disk; remaining rows omitted)  ...
pf-vmtest  pf-hostsel-dep   deployment  Single-node bound workload (placementType=nodeSelector): no failover node available during drain/reboot   Scale this workload down before draining/rebooting its node, or make another eligible worker node available so its pods can reschedule (relax the nodeSelector/nodeAffinity)
pf-vmtest  pf-nn-dep        deployment  Single-node bound workload (placementType=nodeName): no failover node available during drain/reboot   Scale this workload down before draining/rebooting its node, or make another eligible worker node available so its pods can reschedule (remove the hard-coded spec.nodeName from the pod template)
pf-vmtest  pf-rwo-dep       deployment  ERROR: InfoScale CSI-backed deployment is single-node-bound (placementType=none, ownership=unowned, accessMode=ReadWriteOnce): a RWO InfoScale volume attaches to one node at a time, so a single replica cannot run on another node during drain/reboot   Scale this workload down to 0 before draining/rebooting its node and scale it back up afterward
pf-wltest  pf-emptylabel    deployment  Single-node bound workload (placementType=nodeSelector): no failover node available during drain/reboot   Scale this workload down before draining/rebooting its node, or make another eligible worker node available so its pods can reschedule (relax the nodeSelector/nodeAffinity)
pf-wltest  pf-hostsel       deployment  Single-node bound workload (placementType=nodeSelector): no failover node available during drain/reboot   Scale this workload down before draining/rebooting its node, or make another eligible worker node available so its pods can reschedule (relax the nodeSelector/nodeAffinity)
pf-wltest  pf-nn            deployment  Single-node bound workload (placementType=nodeName): no failover node available during drain/reboot   Scale this workload down before draining/rebooting its node, or make another eligible worker node available so its pods can reschedule (remove the hard-coded spec.nodeName from the pod template)
pf-wltest  pf-sel-anti      deployment  Single-node bound workload (placementType=nodeSelector): no failover node available during drain/reboot   Scale this workload down before draining/rebooting its node, or make another eligible worker node available so its pods can reschedule (relax the nodeSelector/nodeAffinity)
pf-wltest  pf-job-rwo       job         ERROR: Job uses InfoScale CSI-backed PVC   Delete the Job to release its InfoScale CSI volume before upgrade
[ERROR] [Workload Sanity] Fix the above issues and re-run preflight before upgrading.

========== PRE-FLIGHT SUMMARY ==========
04-workload-sanity.sh : Some checks failed
03-sourceclust.sh : All checks passed
01-platform.sh : All checks passed
02-ike-versions.sh : All checks passed
========================================
```

### Log save location (upgrade)

The log directory structure is the same as for fresh install. The run prints these paths at the end:

```
All output saved to:  /infoscale-tools-v<version>/preflight/logs/preflight-YYYYMMDD-HHMMSS/preflight.log
VxREST logs saved to: /infoscale-tools-v<version>/preflight/logs/preflight-YYYYMMDD-HHMMSS/consolidated_vxrest_logs.log
Run log directory:    /infoscale-tools-v<version>/preflight/logs/preflight-YYYYMMDD-HHMMSS
Run log archive:      /infoscale-tools-v<version>/preflight/logs/preflight-YYYYMMDD-HHMMSS.zip   (or .tar.gz if zip is not installed)
```

### Checking for failures

At the end of the run, review the summary:

```
========== PRE-FLIGHT SUMMARY ==========
04-workload-sanity.sh : Some checks failed
03-sourceclust.sh     : Some checks failed
01-platform.sh        : All checks passed
02-ike-versions.sh    : All checks passed
=========================================
```

For any rule that reports `Some checks failed`, search the log:

```bash
grep -E "\[ERROR\]|\[WARN\]" /infoscale-tools-v9.3.0/preflight/logs/preflight-YYYYMMDD-HHMMSS/preflight.log
```

For per-disk and per-pod detail, check `preflight-internal.log` in the same directory, or re-run with `-v`.

### Common findings and remediation (upgrade)

#### Platform checks (`01-platform.sh`)

The same platform findings and remediations apply during an upgrade. See the [fresh install table](#common-findings-and-remediation-fresh-install) for the full list. In upgrade mode, these findings also apply:

| Finding | Example output | Remediation |
|---|---|---|
| InfoScaleCluster CR not found | `[ERROR] [Platform] No InfoScale Cluster resource found` | Confirm that the InfoScaleCluster is deployed: `oc get infoscaleclusters -A`. |
| Target OCP version not offered on the current channel | `[WARN] [Platform] Current channel: <channel>` followed by `[WARN] [Platform] Run: oc adm upgrade channel <channel>` | Switch the OCP update channel as shown, then rerun preflight to confirm the target version is offered. |

**OCP channel:** before you start an OCP or combined upgrade, set the update channel to the required version:

```bash
oc adm upgrade channel stable-4.20
```

Replace `stable-4.20` with your target channel, for example `stable-4.19` or `eus-4.18`.

#### IKE version upgrade compatibility (`02-ike-versions.sh`)

| Finding | Example output | Remediation |
|---|---|---|
| IKE not supported on the target OCP | `[ERROR] [IKE & OCP Upgrade Compatibility] IKE 9.3.0 is NOT supported on OCP 4.20.23` | Check the InfoScale support matrix and choose a supported OCP target version. |
| Invalid IKE upgrade path | `[ERROR] [IKE & OCP Upgrade Compatibility] Invalid IKE upgrade path: <current> -> 9.3.0` | Follow the required intermediate hops, for example 8.0.400 → 8.0.410 → 9.1.0 → 9.1.2 → 9.2.0 → 9.2.1 → 9.3.0. See the upgrade compatibility matrix. |

#### Source cluster checks (`03-sourceclust.sh`)

| Finding | Example output | Remediation |
|---|---|---|
| Split brain detected | `[ERROR] [IKE Source Cluster Health] Split brain DETECTED on disk <disk> in pod <pod>`, followed by `[ERROR] [IKE Source Cluster Health] Expected <N> nodes but only <M> are registered with a known name` | Do not proceed. Verify SCSI reservations and cluster interconnect connectivity. Confirm whether this is a real split brain or a false positive, such as excluded disks without keys. Resolve it fully before any upgrade activity. |
| SCSI key node identity unknown | `[ERROR] [IKE Source Cluster Health] Disk <disk>: <N> SCSI key(s) have Node Name reported as 'Unknown'`, followed by `[ERROR] [IKE Source Cluster Health] This indicates a node identity resolution failure` | Check SCSI registration key ownership with `vxfenadm -s /dev/vx/rdmp/<dmpnodename>`. Resolve the node identity failure before you upgrade. |
| Diskgroup not imported | `[WARN] [IKE Source Cluster Health] Diskgroup not imported in pod <pod>` | Check the diskgroup inside the SDS pod with `vxdg list`. Find out why it is not imported, and resolve it before you continue. |
| Disk errors detected | `[ERROR] [IKE Source Cluster Health] Disk errors detected inside pod <pod> on node <node>` | Check disk status inside the SDS pod with `vxdisk -o alldgs list`. Resolve all disk errors before you continue. |
| Volume in NEEDSYNC, or not active or enabled | `[WARN] [IKE Source Cluster Health] Some volumes/snapshots in pod <pod> are in NEEDSYNC state`, or `[WARN] [IKE Source Cluster Health] Some volumes in pod <pod> are not active/enabled` | Check volume status with `vxprint -g <dgname> -ht`. Resync with `vxvol -g <dgname> resync <volname>`. Wait for the sync to finish with `vxtask list`. Do not proceed while a sync is in progress. |
| Snapshot parent-child associations found | `[WARN] [IKE Source Cluster Health] Found snapres child volumes with snap parent snapshots in pod <pod> on node <node>`, followed by `[WARN] [IKE Source Cluster Health] Diskgroup: <dg> (<N> associations)` | Review and clean up the snapshots inside the SDS pod with `vxsnap -g <diskgroup_name> list`. Contact InfoScale Support if the associations cannot be removed safely. |
| Fencing spec and status mismatch (shared or SCSI-3PR setups) | `[ERROR] [IKE Source Cluster Health] <ns>/<name>: fencing disks mismatch for node <node>; spec and status must match exactly in sequence` | Check the fencing configuration with `vxfenconfig -l`. Make sure the fencing disk list in the InfoScaleCluster CR spec matches the status. Resolve all mismatches before you continue. |
| Background VxVM tasks running | `[WARN] [IKE Source Cluster Health] Background VxVM tasks detected in pod <pod>`, followed by `[WARN] [IKE Source Cluster Health] Active task : <task details>` | Wait for the sync tasks to finish with `vxtask list` inside the SDS pod. Do not proceed while background tasks are active. |

#### Workload sanity (`04-workload-sanity.sh`)

| Finding | Blocks upgrade? | When it is safe to proceed |
|---|---|---|
| PVC not bound | Yes | After you fix the storage misconfiguration |
| Pod in an unexpected Pending, CrashLoopBackOff, or ContainerCreating state | Yes | After you investigate and resolve the root cause |
| Job using InfoScale CSI | Yes. Pauses the software upgrade. | The script reports `ERROR: Job uses InfoScale CSI-backed PVC`. Remove the Job, or add the `infoscale.veritas.com/forceMigrate=true` annotation to the InfoScaleCluster CR. The upgrade resumes automatically once the condition is cleared. For a combined upgrade, Jobs using InfoScale CSI are not a blocking check. If the Jobs come from hot-plugged disks on a running VM, see the next row: stop the VM instead of deleting the Jobs. |
| VM with hot-plugged disks (reported as a Job using InfoScale CSI) | Yes for a software upgrade, pauses the upgrade. No action for a combined upgrade. | KubeVirt creates Jobs to manage hot-plug disk attachments. When those disks use InfoScale CSI, the script reports them with the same error as regular Jobs. For a software-only upgrade, stop the VM before you proceed. Stopping the VM removes the hot-plug attachment Jobs automatically. Do not delete the Jobs directly. For a combined upgrade, no action is required. |
| Pod using InfoScale CSI with no rescheduling path (single-node bound, or no owner reference) | Yes for a software upgrade, pauses the upgrade. No action for a combined upgrade. | For a standard software upgrade, delete the pod or add the `infoscale.veritas.com/forceMigrate=true` annotation to the InfoScaleCluster CR. The upgrade resumes automatically once the condition is cleared. Pods without an owner reference are not recreated automatically after deletion. For a combined upgrade, no action is required. |
| Single-node bound Deployment, ReplicaSet, or StatefulSet (not using InfoScale CSI) | Yes | The script reports `Single-node bound workload (placementType=<type>): no failover node available during drain/reboot`. Scale the workload down before you drain or reboot its node, or make another eligible worker node available. You can relax the nodeSelector or nodeAffinity, or remove the hard-coded `spec.nodeName` from the pod template. |
| Single-node bound Deployment, ReplicaSet, or StatefulSet (using InfoScale CSI) | Yes | The script reports `ERROR: InfoScale CSI-backed deployment is single-node-bound`. Scale the workload down to 0 before you drain or reboot its node, then scale it back up afterward. |
| Single-node bound VM using InfoScale CSI | Yes | After you remove the placement constraint and confirm that the VM can migrate to another node |
| HostPath-provisioned VM | Yes for an OCP or combined upgrade | After you stop the VM before the upgrade begins |
| High-priority workload (PriorityClass higher than the CSI DaemonSet) | Yes | After you scale it down to 0, or lower its PriorityClass below the InfoScale CSI node priority |

### Pre-upgrade checklist

Before you proceed, confirm each item:

- [ ] No active split-brain condition
- [ ] All diskgroups, disks, and volumes are healthy
- [ ] No background VxVM sync tasks are running
- [ ] Fencing spec and status are consistent (shared or SCSI-3PR setups)
- [ ] All InfoScale CSI-backed PVCs are bound
- [ ] No pods are in an unexpected Pending, CrashLoopBackOff, or ContainerCreating state
- [ ] No Jobs use InfoScale CSI (standard upgrade), or Jobs are removed or force-annotated (combined upgrade)
- [ ] VMs with hot-plugged disks are stopped before the upgrade (software upgrade only). KubeVirt hot-plug attachment Jobs are reported as `ERROR: Job uses InfoScale CSI-backed PVC`, and stopping the VM clears them. No action is required for a combined upgrade.
- [ ] No pods using InfoScale CSI can't be rescheduled (single-node bound, or no owner reference). They are deleted or force-annotated for a standard upgrade. No action is needed for a combined upgrade.
- [ ] Single-node bound Deployments, ReplicaSets, and StatefulSets (with or without InfoScale CSI) are scaled down, or another eligible worker node is available
- [ ] No single-node bound InfoScale CSI VMs remain, or the placement constraint is removed and failover is validated
- [ ] Applications with a PriorityClass higher than InfoScale CSI are scaled down to 0 or reprioritized
- [ ] HostPath-provisioned VMs are stopped (OCP or combined upgrade)
- [ ] The OCP update channel is set to the required 4.x version (OCP or combined upgrade)

If all items are confirmed, proceed with the upgrade. If any critical item is unresolved, fix it first, then rerun preflight.

### Rerun after fixes

After you fix the issues, run preflight again until all required rules pass:

```bash
./preflight-cli.sh --type upgrade --target-ike 9.3.0 --target-ocp 4.20.23 --all
```
