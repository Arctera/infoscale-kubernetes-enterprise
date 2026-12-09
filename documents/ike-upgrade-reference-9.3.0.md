# InfoScale for Kubernetes 9.3.0 Upgrade Guide

> **Important:** A standalone software (IKE) upgrade from 9.1.0 to 9.3.0 is **not supported**. For this source-to-target, use only a **combined upgrade** (software upgrade merged with the platform or OCP upgrade). Do not attempt a software-only upgrade for 9.1.0 to 9.3.0.

## Contents

- [Overview](#overview)
- [Prerequisites](#prerequisites)
- [InfoScale operator upgrade](#infoscale-operator-upgrade)
- [InfoScale cluster version upgrade (software upgrade)](#infoscale-cluster-version-upgrade-software-upgrade)
- [Combined upgrade](#combined-upgrade)
- [Platform or OpenShift upgrade](#platform-or-openshift-upgrade)
- [Troubleshooting](#troubleshooting)
- [Limitations](#limitations)

---

## Overview

Before you upgrade InfoScale to 9.3.0, make sure the license secret exists. For steps, see the official *InfoScale for Kubernetes 9.3.0 Administrator's Guide*.

If the license secret does not exist, create it before you start the upgrade:

```bash
oc create secret generic infoscale-license -n infoscale-vtas \
  --from-file=infoscale-license.lic=<license_file_location> \
  --dry-run=client -o yaml | oc apply -f -
```

You can upgrade an InfoScale cluster in two steps:

1. Upgrade the InfoScale operator.
2. Upgrade the InfoScale cluster version by changing the Custom Resource (CR) version.

InfoScale upgrade workflows can change with additional preparatory steps, depending on the source version and known issues. These workflows let IKE upgrade without downtime for applications and virtual machines on OpenShift and OpenShift Virtualization (OCP-V).

> **Note:** Complete steps 1 and 2 before you upgrade OpenShift, unless a combined upgrade is supported.

> **Note:** In 9.3.0, the operand images (SDS, CSI, fencing, and toolset) are pulled from your custom registry instead of the Red Hat registry. When you change the CR version, in both the software upgrade and the combined upgrade, also set `spec.customImageRegistry` to `<custom_image_registry>` in the same patch. The custom registry must contain the InfoScale 9.3.0 operand images, must be reachable from every node, and its credentials must be in the cluster global pull secret.

---

## Prerequisites

- Keep the platform stable. Avoid API server saturation, excessive thrashing, and high node resource pressure.
- If you use OpenShift Virtualization, make sure there are enough resources for VM migration.
- Clear all errors and pending remediations reported by the preflight CLI. The preflight CLI comes from the InfoScale Kubernetes Enterprise repository (branch `IKE-9.3.0`, path `scripts/preflight-9.3.0/`). For download and setup, see the *Preflight guide for InfoScale upgrade and fresh install*.
- Check the InfoScale support matrix before you choose your OpenShift upgrade version.
- Complete all pending rollouts and make sure all configurations are in sync.
- Resolve any split-brain issues in the InfoScale cluster before you start the upgrade. This check applies only when data disk fencing is configured.

Run the preflight script in non-interactive mode before you start the upgrade:

```bash
./preflight-cli.sh --type upgrade --target-ike <infoscale_version> --target-ocp <ocp_version> --all

# Example
./preflight-cli.sh --type upgrade --target-ike 9.3.0 --target-ocp 4.22.16 --all
```

For installation, the full command reference, example output, and how to read the results, see the [Preflight guide for InfoScale upgrade and fresh install](https://github.com/Arctera/infoscale-kubernetes-enterprise/blob/IKE-9.3.0/documents/preflight-guide-9.3.0.md)

**Additional checks before an OCP-V upgrade**

Check the SCSI keys inside the SDS pods. The number of keys should equal the number of nodes multiplied by the number of paths per disk:

```bash
oc exec -it <sds_pod_name> -n infoscale-vtas -- bash
vxfenadm -s /dev/vx/rdmp/<dmpnodename>
```

If system memory reservations are exceeded, disable hard eviction settings in the `kubeletconfig`.

---

## InfoScale operator upgrade

1. Log in to the OpenShift console and go to the right page:
   - OpenShift below 4.20: **Operators > Installed Operators**
   - OpenShift 4.20 and above: **Ecosystem > Software Catalog**
2. Confirm that all InfoScale operators are listed.
3. Click **InfoScale SDS Operator**, then select the **Subscription** tab.
4. Click **Update channel**, select `stable-9.3` or `fast`, and click **Save**.
5. For the InfoScale operators, **Upgrade Available** appears in **Status**.
6. Click **InfoScale SDS Operator** or **InfoScale Licensing Operator** to upgrade.
7. In **Subscription**, updates that need approval appear next to **Upgrade Status**. Review the details, then click **Approve**.
8. Wait until the upgrade completes and the operator appears in **Operators > Installed Operators**.

> **Note:** The operator upgrade can need several hops, depending on your current version. For example, an upgrade from 9.1.2 to 9.3.0 follows this path: 9.1.2 > 9.2.0 > 9.2.1 > 9.3.0. An upgrade from 9.2.0 or 9.2.1 to 9.3.0 needs only one hop.

---

## InfoScale cluster version upgrade (software upgrade)

> **Important:** A standalone software (IKE) upgrade from 9.1.0 to 9.3.0 is **not supported**. Use a combined upgrade for this source-to-target.

Before you start the software upgrade:

1. Confirm that the kubelet configuration is applied and its rollout is complete. See [Enabling kubelet inhibitor with systemd](https://github.com/Arctera/infoscale-kubernetes-enterprise/blob/IKE-9.3.0/documents/Enabling-kubelet-inhibitor-9.3.0.md)..
2. If you missed the recommended 9.x kubelet configuration during deployment, apply it now.
3. If you upgrade InfoScale from 8.x to 9.1.2, apply the additional required patch.
4. Change the InfoScale cluster version to the latest version in the CR.
5. Wait for step 3 to complete, then start the platform or OpenShift upgrade, if applicable.

> **Note:** Kubelet inhibitor configuration is a prerequisite for all VIKE releases. Enable it before you start the software upgrade. For steps, see the Prerequisites section of the *InfoScale for Kubernetes 9.3.0 Administrator's Guide*.

**Check whether the kubelet inhibitors are already applied:**

```bash
oc get kubeletconfigs.machineconfiguration.openshift.io -oyaml | grep -i grace
# Expected output:
#   shutdownGracePeriod: 15m
#   shutdownGracePeriodCriticalPods: 5m
```

**Verify on a worker node:**

```bash
ssh core@<worker_node> sudo systemd-inhibit
# Expected: a kubelet entry with WHAT=shutdown and MODE=delay
```

**Patch the InfoScale cluster version to 9.3.0:**

> **Note:** If your operand images currently come from the Red Hat registry, add `"customImageRegistry":"<custom_image_registry>"` to `spec` in this patch.

```bash
oc patch infoscalecluster <cluster_name> -n <namespace> \
  --type=merge -p '{"spec":{"version":"9.3.0","customImageRegistry":"<custom_image_registry>"}}'
```

**Monitor the upgrade:**

```bash
oc get infoscaleclusters -A
# States cycle: Upgrading > Degraded > Healthy > Running
```

### VM migration retries (OCP-V)

During a software upgrade with OCP-V workloads:
- The system retries failed migrations automatically.
- Five total attempts is the recommended maximum (the first attempt plus four retries).
- Do not set the retry count above five. A higher count can interfere with the OCP-V controller's garbage collection.
- If the retries run out, the upgrade pauses. Migrate the VM manually or delete the failed migration resources.

### Upgrade sanity monitoring

Upgrade sanity monitoring protects volumes during a software upgrade:
- Before an older SDS pod is deleted, the system checks for open volume references.
- The system creates temporary "upgrade sanity" pods to run these checks. It deletes them automatically when no open references are found.
- If an open volume reference is found, the upgrade pauses completely.
- When the upgrade pauses, find the pod that holds the volume, then delete or move that pod. The upgrade resumes automatically.

---

## Combined upgrade

A combined upgrade merges the software upgrade with the platform upgrade (such as OCP) into one rollout. This is the recommended approach because it reduces worker node reboots from two rollouts to one.

> **Note:** For upgrades from 9.1.0 to 9.3.0, a combined upgrade is the only supported path. A standalone software upgrade is not supported for this source-to-target.

**Prerequisites**
- Meet all standard upgrade prerequisites.
- Use a combined upgrade only if the target release matrix supports both the new InfoScale stack and the new platform kernel version. If the target kernel is not supported, run a software upgrade first.

**Steps**

1. Upgrade the operator to the latest version before you start any software or platform changes.

2. Patch the InfoScale cluster with the combine-upgrade annotation:

   > **Note:** If your operand images currently come from the Red Hat registry, add `"customImageRegistry":"<custom_image_registry>"` to `spec` in this patch.

   ```bash
   oc patch infoscalecluster <cluster_name> -n infoscale-vtas \
     --type=merge -p \
     '{"metadata":{"annotations":{"infoscale.veritas.com/combine-upgrade":"enabled"}},"spec":{"version":"9.3.0","customImageRegistry":"<custom_image_registry>"}}'
   ```

   Monitor the status:

   ```bash
   oc get infoscaleclusters -A
   # Transitions: Upgrading > OS-Upgrade-Pending
   ```

3. Confirm that the cluster state changes to `OS-Upgrade-Pending`.

4. The fencing, CSI, and toolset pods upgrade automatically. When they are fully updated and the cluster shows `OS-Upgrade-Pending`, start the platform or OpenShift upgrade.

   ```bash
   # Confirm that the CSI nodes are up to date.
   # UP-TO-DATE should equal the number of InfoScale nodes.
   oc get ds -n infoscale-vtas
   ```

5. Monitor the intermediate state while the SDS moves from the old DaemonSet to the new one.

6. Confirm the final state. The old DaemonSet should be removed, and the cluster should show `Healthy`.

---

## Platform or OpenShift upgrade

For the supported platforms, see the supported platforms section of the release documentation.

### Check that the SDS image is tagged for the new kernel

Because the operand images come from a custom registry rather than Red Hat, confirm that the new OpenShift kernel already has a matching SDS image tag in your registry.

Also run the preflight script in non-interactive mode before  to check if this kernel version is supported by InfoScale.


**Step 1: Find the kernel of the new OpenShift version**

```bash
oc get secret pull-secret -n openshift-config \
  --template='{{index .data ".dockerconfigjson" | base64decode}}' > pull-secret.json

oc image info -a pull-secret.json -o json $(oc adm release info -a pull-secret.json --image-for=rhel-coreos \
  quay.io/openshift-release-dev/ocp-release:<ocp_version>-x86_64) | grep -o 'kernel-core-[^"]*' | head -1
```

Example output: `kernel-core-5.14.0-570.104.1.el9_6.x86_64`. The new kernel (`<new_kernel>`) is `5.14.0-570.104.1.el9_6.x86_64`, and `el9_6` means `rhel9.6`.


**Step 2: List the kernel tags in your registry**

Use the section for your registry type.

*Secure (HTTPS) registry*

Log in first. If the certificate is self-signed, copy it to `/etc/containers/certs.d/<registry_host>:5000/ca.crt` before you log in.

```bash
podman login <registry_host>:5000          # Expected: Login Succeeded!
podman search --list-tags --limit 1000 <registry_host>:5000/arctera/infoscale-sds-core
```

Without the login, the search fails with `unauthorized`. Without the certificate, it fails with `x509: certificate signed by unknown authority`.

*Insecure (HTTP) registry*

No login is needed. Add `--tls-verify=false`:

```bash
podman search --list-tags --limit 1000 --tls-verify=false <registry_host>:5000/arctera/infoscale-sds-core
```

**Step 3: Check the result**

Example output:

```
NAME                                             TAG
<registry_host>:5000/arctera/infoscale-sds-core  9.2.1-rhel9.6-5.14.0-570.92.1.el9_6.x86_64
```

To check only the new kernel, add `| grep <new_kernel>` to the search command.

- If `<version>-<os>-<new_kernel>` is listed, you can start the OpenShift update.
- If it is not listed, do not start the OpenShift update. Tag the image for the new kernel (Step 4), then start the update.
- If no tag for `<version>` is listed at all, there is no image to tag from. Do not start the OpenShift update. Contact InfoScale Support.

**Step 4: Tag the SDS image for the new kernel**

Copy an existing tag of the same InfoScale version to the new kernel tag. Pull it, tag it, and push it.

- `<existing_tag>`: an existing tag of the same `<version>` from Step 2, for example `9.3.0-rhel9.6-5.14.0-570.92.1.el9_6.x86_64`.
- `<new_tag>`: `<version>-<os>-<new_kernel>`, where `<os>` comes from the new kernel (`el9_6` becomes `rhel9.6`, `el9_8` becomes `rhel9.8`). For example: `9.3.0-rhel9.6-5.14.0-570.104.1.el9_6.x86_64`.

*Secure (HTTPS) registry*

Log in first (see Step 2 for the certificate).

```bash
podman login <registry_host>:5000
podman pull <registry_host>:5000/arctera/infoscale-sds-core:<existing_tag>
podman tag <registry_host>:5000/arctera/infoscale-sds-core:<existing_tag> \
  <registry_host>:5000/arctera/infoscale-sds-core:<new_tag>
podman push <registry_host>:5000/arctera/infoscale-sds-core:<new_tag>
```

*Insecure (HTTP) registry*

No login is needed. Add `--tls-verify=false` to the pull and push:

```bash
podman pull --tls-verify=false <registry_host>:5000/arctera/infoscale-sds-core:<existing_tag>
podman tag <registry_host>:5000/arctera/infoscale-sds-core:<existing_tag> \
  <registry_host>:5000/arctera/infoscale-sds-core:<new_tag>
podman push --tls-verify=false <registry_host>:5000/arctera/infoscale-sds-core:<new_tag>
```

Run the Step 2 search again with `| grep <new_kernel>`. When `<new_tag>` appears, you can start the OpenShift update.

### Unsupported OCP versions

IKE is not supported on these OpenShift versions, in any channel:

| OCP version | Restriction |
|---|---|
| 4.20.4 | All channels |
| 4.18.29 | All channels |

> **Note:** During an OpenShift upgrade, the master and worker pools usually roll out at the same time. This can cause problems if your master nodes are schedulable. IKE recommends that master nodes are not schedulable. Upgrade the master pool first, wait for it to finish, then start the worker pool upgrade.

You can optionally run the preflight script again to check the health of the InfoScale cluster before the OpenShift upgrade.

During the upgrade, when the Machine Config Operator updates, the cluster shows `OS-Upgrade`:

```bash
oc get infoscalecluster -A
# State: OS-Upgrade > Running (after the OCP upgrade completes)
```

After the OpenShift upgrade finishes, confirm that the cluster shows `Running` before you start any other task.

---

## Troubleshooting

### Paused upgrade due to affined and unmanaged workloads

If a workload is not managed by a standard Kubernetes controller, the InfoScale operator pauses the upgrade:

```
Warning  UpdatePaused  23m (x89 over 41m)  InfoScaleCluster
  ErrorCode=10050 ErrorMsg=Resource is not managed by controller:
  pod test/redis not managed statefulset, replicaset, daemonset on <hostname>
```

**Resolution**
1. Back up and delete the resources that can be safely removed.
2. Annotate the InfoScaleCluster to force the upgrade:

   ```bash
   oc annotate infoscaleclusters <cluster_name> \
     infoscale.veritas.com/forceMigrate=true
   ```

3. After the upgrade finishes, remove the annotation from the InfoScaleCluster resource.

### NFD crash in OCP upgrades from 4.19 to 4.20

If the OCP upgrade is blocked because NFD garbage collector pods crash with readiness failures:

**Resolution:** delete the crashing NFD garbage collector pod. The upgrade continues automatically. The NFD interacts with the OCP cluster operator and blocks the upgrade.

### Upgrades stalled: operators not progressing after Install Plan approval

The InfoScale and License operators share the same operator group. They can cause inconsistencies. Usually both operators create two separate Install Plans, but only one lists both components as owners.

**Resolution:** when you approve the Install Plan, choose the one that shows both operator subscriptions in the preview section.

### Transient node drain failures in OCP-V upgrades

You might see these messages during an OCP-V platform upgrade:

```
error when evicting pods/"virt-launcher-<VM_NAME>" -n "<NAMESPACE>" (will retry after 5s)
```

These messages are harmless and can be ignored. Pod disruption budgets allow more time for VM resources to migrate.

### Resource busy or node busy error during InfoScale upgrade

An upgrade from 8.x to 9.x can get stuck with a "Resource Busy" error when the SDS pods hold stale or incorrect snapshot records and tags.

**Resolution:** use the stale snapshot cleanup script from `infoscale-tools-v9.1.2.tar`:

```bash
# Usage
./snapshot_cleanup.sh -n <namespace> -p <pod_name> [-g <diskgroup>] [-d]

# Options
#   -n <namespace>  OpenShift namespace of the pod (required)
#   -p <pod_name>   InfoScale SDS pod name (required)
#   -g <diskgroup>  specific disk group to process (optional)
#   -d              dry-run mode (optional)

# Example
./snapshot_cleanup.sh -n infoscale-vtas \
  -p <sds_pod_name> \
  -g <diskgroup_name>
```

### Failed VM migrations due to timeouts (upgrade paused)

**Causes**
- The cluster is overloaded, or it doesn't have enough bandwidth for VM migration.
- A migration policy overrides the default settings.
- Too many parallel writes cause dirty pages.
- Migrations take too long to finish.

**Resolution:** delete the VirtualMachineMigration resource that is in an error state. The operator retries automatically.

**To prevent recurrence**
- Set `allowAutoConverge: true` in the KubeVirt resource.
- If you see memory violation alerts, increase the system-slice memory on the nodes. This requires a node rollout.
- Recommended formula for system reservation:

  ```
  systemReserved.memory = min( max(2G, 5% of total RAM per node), 8Gi )
  ```

---

## Limitations

- **Single-node clusters:** you cannot upgrade a single-node InfoScaleCluster. No other node is available to host workloads during the process.
- **FSS clusters:** upgrading clusters deployed with Flexible Storage Sharing (FSS) is not supported in this version.
