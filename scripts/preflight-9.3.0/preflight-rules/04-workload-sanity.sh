#!/bin/bash

# $Id$
# #ident "$Source$ $Revision$"
#
# VT50-2000-2016-84-28-4
# Copyright (c) 2025-2026 Arctera US LLC. All rights reserved.
# Arctera and the Arctera Logo are trademarks or registered trademarks
# of Arctera US LLC or its affiliates in the U.S. and other countries.
# Other names may be trademarks of their respective owners.
#
# THIS SOFTWARE CONTAINS CONFIDENTIAL INFORMATION AND TRADE SECRETS OF ARCTERA US,
# LLC. USE, DISCLOSURE OR REPRODUCTION IS PROHIBITED WITHOUT THE PRIOR EXPRESS WRITTEN
# PERMISSION OF ARCTERA US, LLC.
#
# The Licensed Software and Documentation are deemed to be commercial computer
# software as defined in FAR 12.212 and subject to restricted rights as defined
# in FAR Section 52.227-19 "Commercial Computer Software - Restricted Rights" and
# DFARS 227.7202, Rights in "Commercial Computer Software or Commercial Computer
# Software Documentation," as applicable, and any successor regulations, whether
# delivered by Arctera US, LLC as on premises or hosted services.  Any use,
# modification, reproduction release, performance, display or disclosure of the
# Licensed Software and Documentation by the U.S. Government shall be solely in
# accordance with the terms of this Agreement. $
#


set -euo pipefail

RULE_NAME="Workload Sanity"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

source "${ROOT_DIR}/lib/cr_utils.sh"

KUBE_CLI=""

WORKLOAD_SANITY_CACHE_READY=false
WORKLOAD_SANITY_PODS_JSON=""
WORKLOAD_SANITY_DEPLOYMENT_JSON=""
WORKLOAD_SANITY_STATEFULSET_JSON=""
WORKLOAD_SANITY_DAEMONSET_JSON=""
WORKLOAD_SANITY_REPLICASET_JSON=""
declare -A WORKLOAD_SANITY_INFOSCALE_PVC=()
# PVCs whose access mode is ReadWriteOnce-only (no ReadWriteMany): a RWO volume
# attaches to one node at a time, so a single-replica consumer is node-bound.
declare -A WORKLOAD_SANITY_PVC_RWO=()
declare -A WORKLOAD_SANITY_INFOSCALE_POD=()
# Node-local storage (hostPath / local PV) hard-pins a pod to one node: unlike an
# InfoScale RWO volume (which can reattach elsewhere), these volumes exist only on
# a single node, so the pod has nowhere to go when that node is drained/rebooted.
declare -A WORKLOAD_SANITY_NODELOCAL_PVC=()
declare -A WORKLOAD_SANITY_NODELOCAL_POD=()
config() {
        log_info "[${RULE_NAME}] Configuration successful"

        return 0
}
ensure_context() {
        if [[ -z "${KUBE_CLI:-}" ]]; then
                detect_kube_cli || {
                log_error "[${RULE_NAME}] Failed to detect kube client"
                return 1
                }
        fi
        
        return 0
        }


is_excluded_pod_namespace() {
        local ns="${1:-}"
        is_excluded_namespace "$ns" || [[ "$ns" == cert-manager* ]]
}
is_excluded_namespace() {
        local ns="${1:-}"
        [[ -n "$ns" && "$ns" == openshift-* ]]
}

should_ignore_pod_by_owner_kind() {
        local ns="${1:-}"
        local owner_ref_kinds="${2:-}"
        local pod_name="${3:-}"

        [[ -z "${owner_ref_kinds}" ]] && return 1

        if [[ "${owner_ref_kinds}" == *"StatefulSet"* || "${owner_ref_kinds}" == *"DaemonSet"* || "${owner_ref_kinds}" == *"Deployment"* ]]; then
                return 0
        fi

        if [[ "${owner_ref_kinds}" != *"ReplicaSet"* || -z "${pod_name}" ]]; then
                return 1
        fi

        local owner_rs
        owner_rs=$(jq -r --arg ns "${ns}" --arg pod "${pod_name}" '
                .items[]
                | select(.metadata.namespace == $ns and .metadata.name == $pod)
                | (.metadata.ownerReferences // [])[]?
                | select(.kind == "ReplicaSet")
                | .name
        ' <<<"${WORKLOAD_SANITY_PODS_JSON:-}" 2>/dev/null | head -n1)

        [[ -z "${owner_rs}" ]] && return 1

        jq -e --arg ns "${ns}" --arg rs "${owner_rs}" '
                .items[]
                | select(.metadata.namespace == $ns and .metadata.name == $rs)
                | (.metadata.ownerReferences // [])[]?
                | select(.kind == "Deployment")
        ' <<<"${WORKLOAD_SANITY_REPLICASET_JSON:-}" >/dev/null 2>&1 && return 0

        return 1
}
get_live_pods_json() {
        local pods_json

        if [[ -n "${KUBE_CLI:-}" ]]; then
                pods_json="$(${KUBE_CLI} get pods -A -o json 2>/dev/null || true)"
                if [[ -n "${pods_json}" ]] && jq -e '.items' <<<"${pods_json}" >/dev/null 2>&1; then
                        echo "${pods_json}"
                        return 0
                fi
        fi

        get_manifest_json pods namespaced 2>/dev/null || echo '{"items":[]}'
}

get_live_or_cached_json() {
        local resource="${1:-}"
        local scope="${2:-namespaced}"
        local json=""

        if [[ -n "${KUBE_CLI:-}" ]]; then
                if [[ "$scope" == "cluster" ]]; then
                        json="$(${KUBE_CLI} get ${resource} -o json 2>/dev/null || true)"
                else
                        json="$(${KUBE_CLI} get ${resource} -A -o json 2>/dev/null || true)"
                fi
                if [[ -n "${json}" ]] && jq -e '.items' <<<"${json}" >/dev/null 2>&1; then
                        echo "${json}"
                        return 0
                fi
        fi

        get_manifest_json "${resource}" "${scope}" 2>/dev/null || echo '{"items":[]}'
}

check_pvc_status() {
        local tmpfile="$1"
        local fail=false

        log_info "[${RULE_NAME}] Checking PVC status across all namespaces..."

        while IFS=$'\t' read -r ns pvc phase sc access_modes volume deleting; do
                [[ -z "${pvc}" ]] && continue

                if [[ "${phase}" != "Bound" || "${deleting}" == "true" ]]; then
                        local pvc_issue="PVC not Bound (phase: ${phase:-Unknown}, SC: ${sc:-none})"
                        if [[ "${deleting}" == "true" ]]; then
                                pvc_issue="PVC in Terminating state (phase: ${phase:-Unknown}, SC: ${sc:-none})"
                        fi

                        printf '%s\t%s\t%s\t%s\t%s\n' \
                                "${ns}" "${pvc}" "pvc" \
                                "${pvc_issue}" \
                                "${KUBE_CLI} describe pvc ${pvc} -n ${ns}" >>"$tmpfile"
                        fail=true
                fi
        done < <(
                get_manifest_json pvc namespaced | jq -r '
                .items[] |
                [
                  .metadata.namespace,
                  .metadata.name,
                  (.status.phase // "Unknown"),
                  (.spec.storageClassName // "none"),
                  ((.status.accessModes // []) | join(",")),
                  (.spec.volumeName // "none"),
                  ((.metadata.deletionTimestamp != null) | tostring)
                ] | @tsv
                '
        )

        if [[ "${fail}" == "true" ]]; then
                log_warn "[${RULE_NAME}] Found PVCs that are not Bound or are Terminating."
                return 1
        fi

        return 0
}

init_workload_sanity_cache() {
        [[ "${WORKLOAD_SANITY_CACHE_READY}" == "true" ]] && return 0

        local sc_json pvc_json pv_json
        local -A sc_prov_map=()
        local -A pv_csi_map=()
        local -A pv_nodelocal_map=()

        WORKLOAD_SANITY_PODS_JSON="$(get_live_pods_json)"
        WORKLOAD_SANITY_DEPLOYMENT_JSON="$(get_manifest_json deployment namespaced 2>/dev/null || echo '{"items":[]}')"
        WORKLOAD_SANITY_STATEFULSET_JSON="$(get_manifest_json statefulset namespaced 2>/dev/null || echo '{"items":[]}')"
        WORKLOAD_SANITY_DAEMONSET_JSON="$(get_manifest_json daemonset namespaced 2>/dev/null || echo '{"items":[]}')"
        WORKLOAD_SANITY_REPLICASET_JSON="$(get_manifest_json replicaset namespaced 2>/dev/null || echo '{"items":[]}')"

        sc_json="$(get_live_or_cached_json storageclass cluster)"
        while IFS=$'\t' read -r sc prov; do
                [[ -z "${sc}" || -z "${prov}" ]] && continue
                sc_prov_map["${sc}"]="${prov}"
        done < <(
                jq -r '.items[] | [.metadata.name, (.provisioner // "")] | @tsv' <<<"$sc_json" 2>/dev/null
        )

        pv_json="$(get_live_or_cached_json pv cluster)"
        while IFS=$'\t' read -r pv csi; do
                [[ -z "${pv}" || -z "${csi}" ]] && continue
                pv_csi_map["${pv}"]="${csi}"
        done < <(
                jq -r '.items[] | [.metadata.name, (.spec.csi.driver // .metadata.annotations["pv.kubernetes.io/provisioned-by"] // "")] | @tsv' <<<"$pv_json" 2>/dev/null
        )

        # A PV is node-local when it is a hostPath or local volume: its data physically
        # lives on one node, so any pod consuming it cannot be rescheduled elsewhere.
        while IFS=$'\t' read -r pv nodelocal; do
                [[ -z "${pv}" ]] && continue
                [[ "${nodelocal}" == "true" ]] && pv_nodelocal_map["${pv}"]=1
        done < <(
                jq -r '.items[] | [.metadata.name, (((.spec.local != null) or (.spec.hostPath != null)) | tostring)] | @tsv' <<<"$pv_json" 2>/dev/null
        )

        pvc_json="$(get_live_or_cached_json pvc namespaced)"
        while IFS=$'\037' read -r ns pvc sc vol pvc_prov access_modes; do
                [[ -z "${ns}" || -z "${pvc}" ]] && continue
                # Record RWO-only PVCs (ReadWriteOnce/ReadWriteOncePod with no
                # ReadWriteMany): a RWO volume is node-bound (one node at a time).
                case ",${access_modes}," in
                        *,ReadWriteMany,*) : ;;
                        *,ReadWriteOnce,*|*,ReadWriteOncePod,*) WORKLOAD_SANITY_PVC_RWO["${ns}/${pvc}"]=1 ;;
                esac
                if [[ -n "${pvc_prov}" && "${pvc_prov}" =~ (org.veritas.infoscale|infoscale|veritas) ]]; then
                        WORKLOAD_SANITY_INFOSCALE_PVC["${ns}/${pvc}"]=1
                        continue
                fi


                if [[ -n "${sc}" && "${sc_prov_map["$sc"]:-}" =~ (org\.veritas\.infoscale|infoscale|veritas) ]]; then
                        WORKLOAD_SANITY_INFOSCALE_PVC["${ns}/${pvc}"]=1
                        continue
                fi

                if [[ -n "${vol}" && "${pv_csi_map["$vol"]:-}" =~ (org\.veritas\.infoscale|infoscale|veritas) ]]; then
                        WORKLOAD_SANITY_INFOSCALE_PVC["${ns}/${pvc}"]=1
                        continue
                fi

                # Node-local backing (hostPath / local PV, or the hostpath-provisioner
                # StorageClass) pins any consuming pod to one node with no failover target.
                if [[ -n "${vol}" && -n "${pv_nodelocal_map["$vol"]:-}" ]]; then
                        WORKLOAD_SANITY_NODELOCAL_PVC["${ns}/${pvc}"]=1
                elif [[ -n "${sc}" && "${sc_prov_map["$sc"]:-}" =~ hostpath-provisioner ]]; then
                        WORKLOAD_SANITY_NODELOCAL_PVC["${ns}/${pvc}"]=1
                fi
        done < <(
                jq -r ' .items[] | [.metadata.namespace, .metadata.name, (.spec.storageClassName // ""), (.spec.volumeName // ""), (.metadata.annotations["volume.kubernetes.io/storage-provisioner"] // .metadata.annotations["volume.beta.kubernetes.io/storage-provisioner"] // ""), ((.status.accessModes // .spec.accessModes // []) | join(","))] | join("\u001f") ' <<<"$pvc_json" 2>/dev/null
        )

        while IFS=$'\t' read -r ns pod inline_csi pvcs; do
                [[ -z "${ns}" || -z "${pod}" ]] && continue
                if is_excluded_namespace "$ns"; then
                        continue
                fi
                if [[ "${inline_csi}" == "true" ]]; then
                        WORKLOAD_SANITY_INFOSCALE_POD["${ns}/${pod}"]=1
                        continue
                fi
                IFS="," read -r -a _pvcs <<< "${pvcs:-}"
                for pvc in "${_pvcs[@]}"; do
                        [[ -z "${pvc}" ]] && continue
                        if [[ -n "${WORKLOAD_SANITY_INFOSCALE_PVC["${ns}/${pvc}"]:-}" ]]; then
                                WORKLOAD_SANITY_INFOSCALE_POD["${ns}/${pod}"]=1
                                break
                        fi
                done
        done < <(
                jq -r '
                .items[]
                | [
                  .metadata.namespace,
                  .metadata.name,
                  ((any((.spec.volumes // [])[]?; ((.csi.driver // "") | test("(org\\.veritas\\.infoscale|infoscale|veritas)"; "i")))) | tostring),
                  ([ (.spec.volumes // [])[]? | select(.persistentVolumeClaim?) | .persistentVolumeClaim.claimName ] | unique | join(","))
                ] | @tsv
                ' <<<"$WORKLOAD_SANITY_PODS_JSON" 2>/dev/null
        )

        # Map pods onto node-local storage: either an inline hostPath volume, or a PVC
        # that resolves to hostPath/local backing. Such pods cannot move off their node.
        while IFS=$'\t' read -r ns pod inline_hostpath pvcs; do
                [[ -z "${ns}" || -z "${pod}" ]] && continue
                if is_excluded_namespace "$ns"; then
                        continue
                fi
                if [[ "${inline_hostpath}" == "true" ]]; then
                        WORKLOAD_SANITY_NODELOCAL_POD["${ns}/${pod}"]=1
                        continue
                fi
                IFS="," read -r -a _nl_pvcs <<< "${pvcs:-}"
                for pvc in "${_nl_pvcs[@]}"; do
                        [[ -z "${pvc}" ]] && continue
                        if [[ -n "${WORKLOAD_SANITY_NODELOCAL_PVC["${ns}/${pvc}"]:-}" ]]; then
                                WORKLOAD_SANITY_NODELOCAL_POD["${ns}/${pod}"]=1
                                break
                        fi
                done
        done < <(
                jq -r '
                .items[]
                | [
                  .metadata.namespace,
                  .metadata.name,
                  ((any((.spec.volumes // [])[]?; (has("hostPath")))) | tostring),
                  ([ (.spec.volumes // [])[]? | select(.persistentVolumeClaim?) | .persistentVolumeClaim.claimName ] | unique | join(","))
                ] | @tsv
                ' <<<"$WORKLOAD_SANITY_PODS_JSON" 2>/dev/null
        )

        WORKLOAD_SANITY_CACHE_READY=true
        return 0
}

is_workload_backed_by_infoscale_csi() {
        local ns="$1" name="$2" typ="$3"
        local pvcs workload_json pvc

        init_workload_sanity_cache || return 1

        if [[ "$typ" == "pod" ]]; then
                [[ -n "${WORKLOAD_SANITY_INFOSCALE_POD["${ns}/${name}"]:-}" ]] && return 0
                return 1
        else
                case "$typ" in
                        deployment) workload_json="$WORKLOAD_SANITY_DEPLOYMENT_JSON" ;;
                        statefulset) workload_json="$WORKLOAD_SANITY_STATEFULSET_JSON" ;;
                        daemonset) workload_json="$WORKLOAD_SANITY_DAEMONSET_JSON" ;;
                        job) workload_json="$(get_manifest_json job namespaced 2>/dev/null || echo '{"items":[]}')" ;;
                        *) return 1 ;;
                esac

                pvcs="$(jq -r --arg ns "$ns" --arg name "$name" '
                        .items[]
                        | select(.metadata.namespace == $ns and .metadata.name == $name)
                        | (.spec.template.spec.volumes // [])[]?
                        | select(.persistentVolumeClaim?)
                        | .persistentVolumeClaim.claimName
                ' <<<"$workload_json" 2>/dev/null | sort -u)"
        fi

        [[ -z "$pvcs" ]] && return 1

        while IFS= read -r pvc; do
                [[ -z "$pvc" ]] && continue
                [[ -n "${WORKLOAD_SANITY_INFOSCALE_PVC["${ns}/${pvc}"]:-}" ]] && return 0
        done <<<"$pvcs"

        return 1
}

# True when the workload (Deployment/StatefulSet) is backed by an InfoScale CSI PVC
# that is ReadWriteOnce (no ReadWriteMany). A RWO InfoScale volume attaches to one
# node at a time, so a single-replica consumer is node-bound: it cannot start on
# another node while the volume is still attached to the draining node. A
# ReadWriteMany InfoScale volume is shared and the pod reschedules freely, so it is
# NOT treated as node-bound here.
workload_has_infoscale_rwo_pvc() {
        local ns="$1" name="$2" typ="$3"
        local pvcs workload_json pvc

        init_workload_sanity_cache || return 1

        case "$typ" in
                deployment) workload_json="$WORKLOAD_SANITY_DEPLOYMENT_JSON" ;;
                statefulset) workload_json="$WORKLOAD_SANITY_STATEFULSET_JSON" ;;
                *) return 1 ;;
        esac

        pvcs="$(jq -r --arg ns "$ns" --arg name "$name" '
                .items[]
                | select(.metadata.namespace == $ns and .metadata.name == $name)
                | (.spec.template.spec.volumes // [])[]?
                | select(.persistentVolumeClaim?)
                | .persistentVolumeClaim.claimName
        ' <<<"$workload_json" 2>/dev/null | sort -u)"

        [[ -z "$pvcs" ]] && return 1

        while IFS= read -r pvc; do
                [[ -z "$pvc" ]] && continue
                if [[ -n "${WORKLOAD_SANITY_INFOSCALE_PVC["${ns}/${pvc}"]:-}" \
                        && -n "${WORKLOAD_SANITY_PVC_RWO["${ns}/${pvc}"]:-}" ]]; then
                        return 0
                fi
        done <<<"$pvcs"

        return 1
}

# Mirror of is_workload_backed_by_infoscale_csi, but for node-local (hostPath/local
# PV) backing. A match means the workload's pods are hard-pinned to a single node and
# have nowhere to reschedule when that node is drained/rebooted during upgrade.
is_workload_backed_by_nodelocal_storage() {
        local ns="$1" name="$2" typ="$3"
        local pvcs workload_json pvc

        init_workload_sanity_cache || return 1

        if [[ "$typ" == "pod" ]]; then
                [[ -n "${WORKLOAD_SANITY_NODELOCAL_POD["${ns}/${name}"]:-}" ]] && return 0
                return 1
        else
                case "$typ" in
                        deployment) workload_json="$WORKLOAD_SANITY_DEPLOYMENT_JSON" ;;
                        statefulset) workload_json="$WORKLOAD_SANITY_STATEFULSET_JSON" ;;
                        daemonset) workload_json="$WORKLOAD_SANITY_DAEMONSET_JSON" ;;
                        job) workload_json="$(get_manifest_json job namespaced 2>/dev/null || echo '{"items":[]}')" ;;
                        *) return 1 ;;
                esac

                pvcs="$(jq -r --arg ns "$ns" --arg name "$name" '
                        .items[]
                        | select(.metadata.namespace == $ns and .metadata.name == $name)
                        | (.spec.template.spec.volumes // [])[]?
                        | select(.persistentVolumeClaim?)
                        | .persistentVolumeClaim.claimName
                ' <<<"$workload_json" 2>/dev/null | sort -u)"
        fi

        [[ -z "$pvcs" ]] && return 1

        while IFS= read -r pvc; do
                [[ -z "$pvc" ]] && continue
                [[ -n "${WORKLOAD_SANITY_NODELOCAL_PVC["${ns}/${pvc}"]:-}" ]] && return 0
        done <<<"$pvcs"

        return 1
}
should_ignore_native_workload() {
        local ns="${1:-}"
        local name="${2:-}"
        local typ="${3:-}"

        [[ "$typ" != "deployment" ]] && return 1

        case "${ns}/${name}" in
                cert-manager-operator/cert-manager-operator-controller-manager|infoscale-vtas/infoscale-csi-controller|infoscale-vtas/infoscale-fencing-controller)
                return 0
                ;;
        esac

        return 1
}

check_native_workloads() {
        local tmpfile="$1"
        log_info "[${RULE_NAME}] Checking Kubernetes workloads for single-node affinity or placement locks..."

        init_workload_sanity_cache || return 1
        local node_json
        node_json="$(get_manifest_json nodes cluster 2>/dev/null || echo '{"items":[]}')"
        get_live_pods_json |
                jq -r '
        .items[] |
        {
          ns: .metadata.namespace,
          name: .metadata.name,
          nodeSelector: (.spec.nodeSelector // {}),
          nodeAffinity: (.spec.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution // {}),
          podAffinity: ((((.spec.affinity.podAffinity.requiredDuringSchedulingIgnoredDuringExecution // []) | length) + ((.spec.affinity.podAffinity.preferredDuringSchedulingIgnoredDuringExecution // []) | length))),
          podAntiAffinity: ((((.spec.affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution // []) | length) + ((.spec.affinity.podAntiAffinity.preferredDuringSchedulingIgnoredDuringExecution // []) | length))),
          nodeName: (.spec.nodeName // ""),
          ownerRefCount: ((.metadata.ownerReferences // []) | length),
          ownerRefKinds: [(.metadata.ownerReferences // [])[] | .kind? // empty] | unique,
          phase: (.status.phase // "Unknown"),
          waitingReasons: [
            (.status.initContainerStatuses // [])[],
            (.status.containerStatuses // [])[]
          ] | map(.state.waiting.reason? // empty) | unique,
          kvHotplug: (((.metadata.labels["kubevirt.io"] // "") == "hotplug-disk") or (any((.metadata.ownerReferences // [])[]?; ((.name // "") | startswith("virt-launcher")))))
        } |
        [
          .ns,
          .name,
          "pod",
          "1",
          (if (.nodeSelector|length>0) then "nodeSelector"
           elif (.nodeAffinity|length>0) then "nodeAffinity"
           elif (.podAffinity>0) then "podAffinity"
           elif (.podAntiAffinity>0) then "podAntiAffinity"
           else "none" end),
          .nodeName,
          (.ownerRefCount|tostring),
          (.ownerRefKinds | join(",")),
          .phase,
          (.waitingReasons | join(",")),
          (.kvHotplug | tostring)
        ] | join("\u001f")
      ' | while IFS=$'\037' read -r ns name typ replicas placement nodeName ownerRefCount ownerRefKinds phase waitingReasons kvHotplug; do

                if is_excluded_pod_namespace "$ns"; then
                        continue
                fi

                # A pod in a terminal phase (Succeeded/Failed) normally has no running
                # container, so a node drain cannot disrupt it. But a terminal pod that
                # still holds an InfoScale or node-local PVC stays node-bound until it is
                # deleted (the volume attachment persists), so only skip terminal pods
                # that are NOT storage-pinned - e.g. a finished non-storage Job/helper pod.
                case "${phase:-Unknown}" in
                        Succeeded|Failed)
                                if ! is_workload_backed_by_infoscale_csi "$ns" "$name" "pod" \
                                        && ! is_workload_backed_by_nodelocal_storage "$ns" "$name" "pod"; then
                                        continue
                                fi
                                ;;
                esac

                if [[ "${name}" == virt-launcher-* ]]; then
                        continue
                fi

                # KubeVirt hotplug-disk attachment pods (label kubevirt.io=hotplug-disk,
                # owned by a virt-launcher pod) are backed by an InfoScale CSI PVC. For an
                # InfoScale-only upgrade the owning VM must be powered off, so flag the pod
                # (clearly labelled as a hotplug-disk pod so the owning VM is obvious).
                if [[ "${kvHotplug}" == "true" ]]; then
                        if is_workload_backed_by_infoscale_csi "$ns" "$name" "pod"; then
                                printf "%s\t%s\t%s\t%s\t%s\n" \
                                        "$ns" "$name" "$typ" \
                                        "ERROR: InfoScale CSI-backed KubeVirt hotplug-disk pod detected (attachment pod for a VM's hotplugged disk). For an InfoScale-only upgrade, the owning VM must be powered off before the upgrade." \
                                        "Power off the owning VM before the InfoScale upgrade, then power it back on afterward" >>"$tmpfile"
                        fi
                        continue
                fi

                if should_ignore_pod_by_owner_kind "$ns" "${ownerRefKinds:-}" "$name"; then
                        continue
                fi

                local owner_ref_type csi_type state_flags
                owner_ref_type="withoutOwnerRef"
                if [[ "${ownerRefCount:-0}" =~ ^[0-9]+$ ]] && (( ownerRefCount > 0 )); then
                        owner_ref_type="withOwnerRef"
                fi

                csi_type="non-InfoScale"
                if is_workload_backed_by_infoscale_csi "$ns" "$name" "pod"; then
                        csi_type="InfoScale-CSI"
                        printf "%s\t%s\t%s\t%s\t%s\n" \
                                "$ns" "$name" "$typ" \
                                "ERROR: InfoScale CSI-backed pod detected (ownerRefType=${owner_ref_type}, phase=${phase:-Unknown}, waitingReasons=${waitingReasons:-none})" \
                                "Scale this workload down (or stop it) before draining/rebooting its node and restore it afterward" >>"$tmpfile"
                fi

                if is_workload_backed_by_nodelocal_storage "$ns" "$name" "pod"; then
                        csi_type="node-local"
                        printf "%s\t%s\t%s\t%s\t%s\n" \
                                "$ns" "$name" "$typ" \
                                "ERROR: Node-local storage-backed pod detected (hostPath/local PV, ownerRefType=${owner_ref_type}, phase=${phase:-Unknown}): pod is pinned to its current node and cannot reschedule on drain/reboot" \
                                "Migrate data off hostPath/local storage or ensure the workload tolerates node loss before upgrade" >>"$tmpfile"
                fi

                printf "%s\t%s\t%s\t%s\t%s\n" \
                        "$ns" "$name" "$typ" \
                        "Pod detected (ownerRefType=${owner_ref_type}, csiType=${csi_type}, placementType=${placement})" \
                        "Validate whether this pod can be recreated or safely rescheduled during upgrade" >>"$tmpfile"

                state_flags=()
                if [[ "${phase:-Unknown}" == "Pending" ]]; then
                        state_flags+=("Pending")
                fi
                if [[ "${waitingReasons:-}" == *"CrashLoopBackOff"* ]]; then
                        state_flags+=("CrashLoopBackOff")
                fi

                if [[ "${#state_flags[@]}" -gt 0 ]]; then
                        local state_summary
                        state_summary=$(IFS=','; echo "${state_flags[*]}")
                        printf "%s\t%s\t%s\t%s\t%s\n" \
                                "$ns" "$name" "$typ" \
                                "ERROR: Pod in blocking state (state=${state_summary}, ownerRefType=${owner_ref_type}, csiType=${csi_type}, phase=${phase:-Unknown}, waitingReasons=${waitingReasons:-none})" \
                                "Investigate scheduling/container failures and clear blocking state before upgrade" >>"$tmpfile"
                fi
        done

        for type in deployment statefulset daemonset job; do
                get_manifest_json "$type" namespaced |
                        jq -r --arg TYPE "$type" '
        .items[] |
        {
          ns: .metadata.namespace,
          name: .metadata.name,
          nodeSelector: (.spec.template.spec.nodeSelector // {}),
          nodeAffinity: (.spec.template.spec.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution // {}),
          podAffinity: ((((.spec.template.spec.affinity.podAffinity.requiredDuringSchedulingIgnoredDuringExecution // []) | length) + ((.spec.template.spec.affinity.podAffinity.preferredDuringSchedulingIgnoredDuringExecution // []) | length))),
          podAntiAffinity: ((((.spec.template.spec.affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution // []) | length) + ((.spec.template.spec.affinity.podAntiAffinity.preferredDuringSchedulingIgnoredDuringExecution // []) | length))),
          nodeName: (.spec.template.spec.nodeName // ""),
          ownerRefs: (.metadata.ownerReferences // []),
          replicas: (.spec.replicas // 1),
          jobActive: (if $TYPE == "job" then (.status.active // 0) else 0 end),
          reqPodConstraint: ((((.spec.template.spec.affinity.podAffinity.requiredDuringSchedulingIgnoredDuringExecution // []) | length) > 0) or (((.spec.template.spec.affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution // []) | length) > 0))
        } |
        [
          .ns,
          .name,
          $TYPE,
          (.replicas|tostring),
          (if ((.nodeName // "") != "") then "nodeName"
           elif (.nodeSelector|length>0) then "nodeSelector"
           elif (.nodeAffinity|length>0) then "nodeAffinity"
           elif (.podAffinity>0) then "podAffinity"
           elif (.podAntiAffinity>0) then "podAntiAffinity"
           else "none" end),
          (if (.ownerRefs|length>0) then "owned" else "unowned" end),
          (.jobActive|tostring),
          (.reqPodConstraint|tostring)
        ] | @tsv
      ' | while IFS=$'\t' read -r ns name typ replicas placement ownership job_active req_pod_constraint; do

                        if is_excluded_namespace "$ns"; then
                                continue
                        fi

                        if [[ "$ns" == "cert-manager" && "$typ" == "deployment" ]]; then
                                case "$name" in
                                        cert-manager|cert-manager-cainjector|cert-manager-webhook)
                                        continue
                                        ;;
                                esac
                        fi

                        if [[ "$typ" == "daemonset" ]]; then
                                continue
                        fi

                        if should_ignore_native_workload "$ns" "$name" "$typ"; then
                                continue
                        fi

                        # An InfoScale CSI-backed Job blocks the upgrade even after it has
                        # finished: its PVC (and the InfoScale volume attachment) persists
                        # until the Job object is removed, so it must be surfaced
                        # regardless of completion state. Keep this check ahead of the
                        # inactive-Job skip below.
                        if [[ "$typ" == "job" ]] && is_workload_backed_by_infoscale_csi "$ns" "$name" "$typ"; then
                                printf "%s\t%s\t%s\t%s\t%s\n" \
                                        "$ns" "$name" "$typ" \
                                        "ERROR: Job uses InfoScale CSI-backed PVC" \
                                        "Delete the Job to release its InfoScale CSI volume before upgrade" >>"$tmpfile"
                        fi

                        # A Job with no active pods (completed, failed-and-exhausted, or
                        # suspended) runs no pod, so its placement cannot pin a running
                        # workload to a node. Skip the placement/single-node checks below
                        # for inactive Jobs; the InfoScale-PVC block above still applies.
                        if [[ "$typ" == "job" && "${job_active:-0}" == "0" ]]; then
                                continue
                        fi

                        local nodes node_count workload_json selector_json

                        case "$typ" in
                                deployment) workload_json="$WORKLOAD_SANITY_DEPLOYMENT_JSON" ;;
                                statefulset) workload_json="$WORKLOAD_SANITY_STATEFULSET_JSON" ;;
                                daemonset) workload_json="$WORKLOAD_SANITY_DAEMONSET_JSON" ;;
                                job) workload_json="$(get_manifest_json job namespaced 2>/dev/null || echo '{"items":[]}')" ;;
                                *) workload_json='{"items":[]}' ;;
                        esac

                        selector_json=$(jq -c --arg ns "$ns" --arg name "$name" '
                                .items[]
                                | select(.metadata.namespace == $ns and .metadata.name == $name)
                                | (.spec.selector.matchLabels // {})
                        ' <<<"$workload_json" 2>/dev/null | head -n1)

                        if [[ "$typ" == "job" ]] && [[ -z "$selector_json" || "$selector_json" == "{}" ]]; then
                                selector_json=$(jq -c --arg ns "$ns" --arg name "$name" '
                                        .items[]
                                        | select(.metadata.namespace == $ns and .metadata.name == $name)
                                        | (.spec.template.metadata.labels // {})
                                ' <<<"$workload_json" 2>/dev/null | head -n1)
                        fi

                        if [[ -n "$selector_json" && "$selector_json" != "{}" ]]; then
                                nodes=$(jq -r --arg ns "$ns" --argjson sel "$selector_json" '
                                        def selector_match($labels; $sel):
                                                ($sel | to_entries | all(.key as $k | (($labels | has($k)) and (($labels[$k] | tostring) == (.value | tostring)))));
                                        .items[]
                                        | select(.metadata.namespace == $ns)
                                        | select(selector_match((.metadata.labels // {}); $sel))
                                        | .spec.nodeName // empty
                                ' <<<"$WORKLOAD_SANITY_PODS_JSON" 2>/dev/null | sed '/^$/d' | sort -u | xargs || true)
                        else
                                nodes=""
                        fi

                        if [[ -z "$nodes" ]]; then
                                nodes="none"
                                node_count=0
                        else
                                node_count=$(wc -w <<< "$nodes")
                        fi

                        if [[ "$placement" == "podAffinity" || "$placement" == "podAntiAffinity" ]]; then
                                printf "%s\t%s\t%s\t%s\t%s\n" \
                                        "$ns" "$name" "$typ" \
                                        "Affinity-based workload detected (placementType=${placement}, ownership=${ownership})" \
                                        "Validate affinity terms and ensure alternate nodes exist for safe drain/reschedule" >>"$tmpfile"
                        fi

                        # For a nodeSelector/nodeAffinity placement, "currently on <=1
                        # node" is not proof of single-node binding: a single-replica
                        # controller-managed workload always occupies exactly one node,
                        # yet its controller can reschedule it onto any ready worker that
                        # still satisfies the selector/affinity. Count the ready workers
                        # the constraint actually admits (same matching logic as the VM
                        # check) and only treat the workload as node-bound when <=1 worker
                        # is eligible. Storage-based single-node binding (InfoScale /
                        # node-local) is handled separately below; podAffinity /
                        # podAntiAffinity keep the existing current-placement heuristic.
                        local eligible_node_count=2
                        if [[ "$placement" == "nodeSelector" || "$placement" == "nodeAffinity" ]]; then
                                # Extract just this workload's nodeSelector + required nodeAffinity
                                # terms (small), then match them against the node list. node_json
                                # is piped on stdin - NOT passed as an argv --argjson - because a
                                # real cluster's node list easily exceeds the per-argument byte
                                # limit (MAX_ARG_STRLEN), which would make jq fail and the count
                                # fall back to 0 (flagging every workload). Mirrors the VM check.
                                local wl_nodeselector wl_nodeterms wl_tolerations wl_affinity_unsupported
                                wl_nodeselector=$(jq -c --arg ns "$ns" --arg name "$name" '
                                        .items[]
                                        | select(.metadata.namespace == $ns and .metadata.name == $name)
                                        | (.spec.template.spec.nodeSelector // {})
                                ' <<<"$workload_json" 2>/dev/null | head -n1)
                                wl_nodeterms=$(jq -c --arg ns "$ns" --arg name "$name" '
                                        .items[]
                                        | select(.metadata.namespace == $ns and .metadata.name == $name)
                                        | (.spec.template.spec.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms // [])
                                ' <<<"$workload_json" 2>/dev/null | head -n1)
                                wl_tolerations=$(jq -c --arg ns "$ns" --arg name "$name" '
                                        .items[]
                                        | select(.metadata.namespace == $ns and .metadata.name == $name)
                                        | (.spec.template.spec.tolerations // [])
                                ' <<<"$workload_json" 2>/dev/null | head -n1)
                                [[ -z "$wl_nodeselector" ]] && wl_nodeselector='{}'
                                [[ -z "$wl_nodeterms" ]] && wl_nodeterms='[]'
                                [[ -z "$wl_tolerations" ]] && wl_tolerations='[]'

                                # Conservative bail: required nodeAffinity may use matchFields
                                # (e.g. metadata.name) or the numeric Gt/Lt operators, which this
                                # label matcher does not evaluate. Rather than over-count eligible
                                # nodes and wrongly suppress a real lock, treat such a workload as
                                # not provably reschedulable (count 0 -> still flagged).
                                wl_affinity_unsupported=$(jq -r '
                                        ([ .[]? | (.matchFields // []) | length ] | add // 0) as $mf
                                        | ([ .[]? | (.matchExpressions // [])[]? | select((.operator // "") == "Gt" or (.operator // "") == "Lt") ] | length) as $gl
                                        | (($mf > 0) or ($gl > 0))
                                ' <<<"$wl_nodeterms" 2>/dev/null | head -n1)

                                if [[ "$wl_affinity_unsupported" == "true" ]]; then
                                        eligible_node_count=0
                                else
                                        # Count ready worker nodes that are schedulable (not
                                        # cordoned), tolerate the workload's taints, and satisfy its
                                        # nodeSelector + nodeAffinity. A matching node that is
                                        # cordoned or carries an untolerated NoSchedule/NoExecute
                                        # taint cannot host the pod, so it must not count as failover.
                                        eligible_node_count=$(jq -r --argjson sel "$wl_nodeselector" --argjson terms "$wl_nodeterms" --argjson tols "$wl_tolerations" '
                                                def expr_match($labels; $expr):
                                                        ($expr.operator // "In") as $op
                                                        | ($expr.key // "") as $k
                                                        | ($expr.values // []) as $vals
                                                        | if $op == "In" then (($labels | has($k)) and ($vals | index($labels[$k]) != null))
                                                          elif $op == "Exists" then ($labels | has($k))
                                                          elif $op == "NotIn" then ((($labels | has($k)) | not) or ($vals | index($labels[$k]) == null))
                                                          elif $op == "DoesNotExist" then (($labels | has($k)) | not)
                                                          else false end;
                                                def selector_match($labels; $sel):
                                                        ($sel | to_entries | all(.key as $k | (($labels | has($k)) and (($labels[$k] | tostring) == (.value | tostring)))));
                                                def term_match($labels; $term):
                                                        (if ((($term.matchExpressions // []) | length) == 0) and ((($term.matchFields // []) | length) == 0) then false else (($term.matchExpressions // []) | all(expr_match($labels; .))) end);
                                                def affinity_match($labels; $terms):
                                                        if ($terms | length) == 0 then true else any($terms[]; term_match($labels; .)) end;
                                                def tolerated($t; $ts):
                                                        any($ts[]?;
                                                          if ((.operator // "Equal") == "Exists") then
                                                            (((.key // "") == "") or (.key == $t.key)) and (((.effect // "") == "") or (.effect == $t.effect))
                                                          else
                                                            (.key == $t.key) and (((.effect // "") == "") or (.effect == $t.effect)) and ((.value // "") == ($t.value // ""))
                                                          end);
                                                [ .items[]
                                                  | select((.metadata.labels // {}) | has("node-role.kubernetes.io/worker"))
                                                  | select((.status.conditions // []) | any(.type == "Ready" and .status == "True"))
                                                  | select((.spec.unschedulable // false) | not)
                                                  | . as $n
                                                  | select(([ ($n.spec.taints // [])[] | select(.effect == "NoSchedule" or .effect == "NoExecute") | select(tolerated(.; $tols) | not) ] | length) == 0)
                                                  | select(selector_match((.metadata.labels // {}); $sel))
                                                  | select(affinity_match((.metadata.labels // {}); $terms))
                                                ] | length
                                        ' <<<"$node_json" 2>/dev/null | head -n1)
                                        [[ "$eligible_node_count" =~ ^[0-9]+$ ]] || eligible_node_count=0
                                fi
                        fi

                        local flag_single_node=false
                        if [[ "$placement" == "nodeName" ]]; then
                                # A pod-template spec.nodeName hard-binds every replica to one
                                # named node, bypassing the scheduler entirely. If that node is
                                # drained/rebooted the pod cannot be recreated anywhere else, so
                                # the workload is single-node-bound regardless of the current
                                # pod count.
                                flag_single_node=true
                        elif [[ "$placement" != "none" && "$node_count" -le 1 ]]; then
                                if [[ "$placement" == "nodeSelector" || "$placement" == "nodeAffinity" ]]; then
                                        if [[ "$req_pod_constraint" == "true" ]]; then
                                                # The workload also has a required podAffinity/
                                                # podAntiAffinity that this node-eligibility count
                                                # does not evaluate, so the node constraint alone
                                                # cannot prove the pod can reschedule elsewhere.
                                                # Stay conservative and keep the current-placement
                                                # heuristic (flag when it occupies <=1 node).
                                                flag_single_node=true
                                        elif [[ "$eligible_node_count" -le 1 ]]; then
                                                flag_single_node=true
                                        fi
                                else
                                        flag_single_node=true
                                fi
                        fi

                        if [[ "$flag_single_node" == "true" ]]; then
                                # Every placement-locked single-node-bound workload gets the same
                                # clear remediation: scale it down before its node is drained, or
                                # make another eligible worker node available so the pods can
                                # reschedule. A short placement-specific hint is appended.
                                local snb_fix="Scale this workload down before draining/rebooting its node, or make another eligible worker node available so its pods can reschedule"
                                case "$placement" in
                                        nodeName) snb_fix="${snb_fix} (remove the hard-coded spec.nodeName from the pod template)" ;;
                                        nodeSelector|nodeAffinity) snb_fix="${snb_fix} (relax the nodeSelector/nodeAffinity)" ;;
                                        podAffinity|podAntiAffinity) snb_fix="${snb_fix} (relax the pod affinity/anti-affinity)" ;;
                                esac
                                printf "%s\t%s\t%s\t%s\t%s\n" \
                                        "$ns" "$name" "$typ" \
                                        "Single-node bound workload (placementType=$placement): no failover node available during drain/reboot" \
                                        "$snb_fix" >>"$tmpfile"
                        fi

                        # An InfoScale CSI-backed Deployment/StatefulSet is node-bound only when
                        # its InfoScale volume is ReadWriteOnce: a RWO volume attaches to one node
                        # at a time, so a single replica cannot run on another node while the
                        # volume is still attached during a drain/reboot. A ReadWriteMany InfoScale
                        # volume is shared and the controller reschedules the pod freely, so having
                        # one replica is NOT by itself single-node-bound. Placement pins and
                        # node-local backing are handled by the placement and node-local checks.
                        if [[ "$typ" == "deployment" || "$typ" == "statefulset" ]] && workload_has_infoscale_rwo_pvc "$ns" "$name" "$typ"; then
                                printf "%s\t%s\t%s\t%s\t%s\n" \
                                        "$ns" "$name" "$typ" \
                                        "ERROR: InfoScale CSI-backed $typ is single-node-bound (placementType=${placement}, ownership=${ownership}, accessMode=ReadWriteOnce): a RWO InfoScale volume attaches to one node at a time, so a single replica cannot run on another node during drain/reboot" \
                                        "Scale this workload down to 0 before draining/rebooting its node and scale it back up afterward" >>"$tmpfile"
                        fi

                        # Node-local (hostPath/local PV) backing hard-pins pods to one node —
                        # a stronger lock than InfoScale RWO, since the data cannot reattach
                        # elsewhere. Flag these Deployments/StatefulSets so a single-node-bound
                        # workload is never missed before an upgrade drain/reboot.
                        if [[ "$typ" == "deployment" || "$typ" == "statefulset" ]] && is_workload_backed_by_nodelocal_storage "$ns" "$name" "$typ"; then
                                local nodelocal_single_node="no"
                                [[ "$node_count" -le 1 ]] && nodelocal_single_node="yes"
                                printf "%s\t%s\t%s\t%s\t%s\n" \
                                        "$ns" "$name" "$typ" \
                                        "ERROR: Node-local storage-backed $typ detected (hostPath/local PV, placementType=${placement}, ownership=${ownership}, currentNodeCount=${node_count}, singleNodeBound=${nodelocal_single_node}): pods are pinned to one node and cannot reschedule on drain/reboot" \
                                        "Migrate data off hostPath/local storage or add redundancy so the workload survives node loss before upgrade" >>"$tmpfile"
                        fi
                done
        done

}
print_workload_constraints_warning() {
        local rule="$1"

        log_warn "[${rule}] Workload risks detected — resolve all issues before proceeding with upgrade."
        log_warn "[${rule}] The table below lists each affected workload, the issue found, and the recommended fix."
}



check_infoscale_vms_cached() {
        local tmpfile="$1"
        log_info "[${RULE_NAME}] Checking Infoscale PVC-backed VMs for RWX & LiveMigratable..."

        local fail=false
        local vm_list vm_json vmi_json dv_json pvc_json

        # Reuse the shared cache which already identifies all InfoScale-backed PVCs
        # (handles SC provisioner, PV CSI driver, and PVC annotation fallbacks)
        init_workload_sanity_cache || return 1

        vm_json="$(get_live_or_cached_json vm namespaced)"
        if [[ "$(jq -r '.items | length' <<<"$vm_json" 2>/dev/null || echo 0)" -eq 0 ]]; then
                log_info "[${RULE_NAME}] No VirtualMachine resources found, skipping."
                return 0
        fi

        vmi_json="$(get_live_or_cached_json vmi namespaced)"
        dv_json="$(get_live_or_cached_json dv namespaced)"
        pvc_json="$(get_live_or_cached_json pvc namespaced)"

        # Collect every PVC/DV volume from VM template spec and VMI spec, deduplicated
        vm_list=$(
                {
                        jq -r '
                          .items[] |
                          .metadata.namespace as $ns |
                          .metadata.name as $vm |
                          (.spec.template.spec.volumes // [])[] |
                          if has("persistentVolumeClaim") then
                            "\($ns) \($vm) pvc \(.persistentVolumeClaim.claimName)"
                          elif has("dataVolume") then
                            "\($ns) \($vm) dv \(.dataVolume.name)"
                          else
                            empty
                          end
                        ' <<<"$vm_json" 2>/dev/null || true

                        jq -r '
                          .items[] |
                          .metadata.namespace as $ns |
                          .metadata.name as $vm |
                          (.spec.volumes // [])[] |
                          if has("persistentVolumeClaim") then
                            "\($ns) \($vm) pvc \(.persistentVolumeClaim.claimName)"
                          elif has("dataVolume") then
                            "\($ns) \($vm) dv \(.dataVolume.name)"
                          else
                            empty
                          end
                        ' <<<"$vmi_json" 2>/dev/null || true
                } | sed '/^$/d' | sort -u
        )

        # A stopped/halted VM has no running VMI: its volume is not attached to any
        # node, so it cannot block a node drain, and the "power off" remediation is
        # already satisfied (the finding would be unsatisfiable). Build the set of VMs
        # that have a running instance so stopped/halted VMs can be skipped below.
        local -A vm_has_vmi=()
        while read -r _vmi_ns _vmi_name; do
                [[ -n "$_vmi_name" ]] && vm_has_vmi["$_vmi_ns/$_vmi_name"]=1
        done < <(jq -r '.items[]? | "\(.metadata.namespace) \(.metadata.name)"' <<<"$vmi_json" 2>/dev/null)

        while read -r ns vm vtype vol; do
                [[ -z "$vol" ]] && continue
                [[ -z "${vm_has_vmi["$ns/$vm"]:-}" ]] && continue

                local pvc access_mode migratable sc

                if [[ "$vtype" == "pvc" ]]; then
                        pvc="$vol"
                else
                        # DataVolume -> PVC resolution with multiple fallbacks for non-simple disk flows
                        pvc=$(jq -r --arg ns "$ns" --arg dv "$vol" '
                          .items[]
                          | select(.metadata.namespace == $ns and .metadata.name == $dv)
                          | .status.claimName // empty
                        ' <<<"$dv_json" 2>/dev/null | head -n1)

                        if [[ -z "$pvc" ]]; then
                                pvc=$(jq -r --arg ns "$ns" --arg dv "$vol" '
                                  .items[]
                                  | select(.metadata.namespace == $ns)
                                  | select(any((.metadata.ownerReferences // [])[]?; .kind == "DataVolume" and .name == $dv))
                                  | .metadata.name
                                ' <<<"$pvc_json" 2>/dev/null | head -n1)
                        fi

                        if [[ -z "$pvc" ]]; then
                                pvc=$(jq -r --arg ns "$ns" --arg dv "$vol" '
                                  .items[]
                                  | select(.metadata.namespace == $ns)
                                  | select((.metadata.annotations["cdi.kubevirt.io/storage.populatedFor"] // "") == $dv
                                           or (.metadata.annotations["cdi.kubevirt.io/dataVolumeName"] // "") == $dv)
                                  | .metadata.name
                                ' <<<"$pvc_json" 2>/dev/null | head -n1)
                        fi

                        [[ -z "$pvc" ]] && pvc="$vol"
                        [[ -z "$pvc" ]] && continue
                fi

                sc=$(jq -r --arg ns "$ns" --arg pvc "$pvc" '
                  .items[]
                  | select(.metadata.namespace == $ns and .metadata.name == $pvc)
                  | .spec.storageClassName // empty
                ' <<<"$pvc_json" 2>/dev/null | head -n1)

                # Use shared InfoScale map, but also fall back to StorageClass name heuristic.
                local is_infoscale_pvc sc_lc
                is_infoscale_pvc=false
                if [[ -n "${WORKLOAD_SANITY_INFOSCALE_PVC["${ns}/${pvc}"]:-}" ]]; then
                        is_infoscale_pvc=true
                else
                        sc_lc="$(printf '%s' "${sc:-}" | tr '[:upper:]' '[:lower:]')"
                        [[ "$sc_lc" =~ (infoscale|veritas) ]] && is_infoscale_pvc=true
                fi
                [[ "$is_infoscale_pvc" != "true" ]] && continue

                access_mode=$(jq -r --arg ns "$ns" --arg pvc "$pvc" '
                  .items[]
                  | select(.metadata.namespace == $ns and .metadata.name == $pvc)
                  | .status.accessModes[0] // .spec.accessModes[0] // empty
                ' <<<"$pvc_json" 2>/dev/null | head -n1)

                migratable=$(jq -r --arg ns "$ns" --arg vm "$vm" '
                  .items[]
                  | select(.metadata.namespace == $ns and .metadata.name == $vm)
                  | (.status.conditions // [])[]?
                  | select(.type == "LiveMigratable")
                  | .status // empty
                ' <<<"$vmi_json" 2>/dev/null | head -n1)
                if [[ -z "$migratable" ]]; then
                        migratable=$(jq -r --arg ns "$ns" --arg vm "$vm" '
                          .items[]
                          | select(.metadata.namespace == $ns and .metadata.name == $vm)
                          | (.status.conditions // [])[]?
                          | select(.type == "LiveMigratable")
                          | .status // empty
                        ' <<<"$vm_json" 2>/dev/null | head -n1)
                fi

                # An RWO disk cannot attach on a second node, and a PVC's access mode is
                # immutable after creation, so an RWO-backed VM is non-live-migratable and
                # node-bound. A shared (RWX) disk that still reports LiveMigratable=False is
                # likewise node-bound; require an explicit "False" so a stopped VM (no
                # condition -> unknown) on shared storage is not flagged. Emit a single
                # non-live-migratable finding per VM (the PVC cannot be converted, so there
                # is no point flagging the access mode as a separate issue).
                local nonmig_reason=""
                if [[ "$access_mode" != "ReadWriteMany" ]]; then
                        nonmig_reason="RWO disk (accessMode: ${access_mode:-unknown}); PVC access mode cannot be changed after creation"
                elif [[ "$migratable" == "False" ]]; then
                        nonmig_reason="LiveMigratable=False"
                fi
                if [[ -n "$nonmig_reason" ]]; then
                        printf "%s\t%s\t%s\t%s\t%s\n" \
                                "$ns" "$vm" "vm" \
                                "ERROR: VM is not live-migratable (PVC: ${pvc}, SC: ${sc:-unknown}, ${nonmig_reason}): node-bound, cannot move during node drain/reboot" \
                                "Power off (cold-migrate) the VM before draining its node; expect downtime" >>"$tmpfile"
                        fail=true
                fi

        done <<<"$vm_list"

        if [[ "$fail" == "true" ]]; then
                log_warn "[${RULE_NAME}] Found InfoScale CSI-backed VMs that are not RWX or not LiveMigratable."
                return 1
        fi
        return 0
}

# A VM can live-migrate only when its disks are ReadWriteMany (shared) AND the VMI
# reports LiveMigratable=True. A ReadWriteOnce disk cannot attach on a second node,
# so an RWO-backed VM is non-live-migratable: it is node-bound and has nowhere to go
# when its node is drained/rebooted during upgrade. This mirrors the RWX &
# LiveMigratable gate that check_infoscale_vms_cached applies to InfoScale VMs, but
# for every OTHER backing (e.g. plain CSI RWO). InfoScale-backed VMs are skipped here
# (handled by check_infoscale_vms_cached); node-local / hostPath-backed VMs are
# skipped too (handled by check_virtual_machines) so neither is double-flagged.
check_non_infoscale_rwo_vms_cached() {
        local tmpfile="$1"
        log_info "[${RULE_NAME}] Checking non-InfoScale PVC-backed VMs for RWX & LiveMigratable (RWO VMs are non-live-migratable)..."

        local fail=false
        local vm_list vm_json vmi_json dv_json pvc_json sc_json

        # Reuse the shared cache (InfoScale + node-local PVC maps) for exclusion logic.
        init_workload_sanity_cache || return 1

        vm_json="$(get_live_or_cached_json vm namespaced)"
        if [[ "$(jq -r '.items | length' <<<"$vm_json" 2>/dev/null || echo 0)" -eq 0 ]]; then
                log_info "[${RULE_NAME}] No VirtualMachine resources found, skipping."
                return 0
        fi

        vmi_json="$(get_live_or_cached_json vmi namespaced)"
        dv_json="$(get_live_or_cached_json dv namespaced)"
        pvc_json="$(get_live_or_cached_json pvc namespaced)"
        sc_json="$(get_live_or_cached_json storageclass cluster)"

        # Collect every PVC/DV volume from VM template spec and VMI spec, deduplicated
        # (identical collection to check_infoscale_vms_cached).
        vm_list=$(
                {
                        jq -r '
                          .items[] |
                          .metadata.namespace as $ns |
                          .metadata.name as $vm |
                          (.spec.template.spec.volumes // [])[] |
                          if has("persistentVolumeClaim") then
                            "\($ns) \($vm) pvc \(.persistentVolumeClaim.claimName)"
                          elif has("dataVolume") then
                            "\($ns) \($vm) dv \(.dataVolume.name)"
                          else
                            empty
                          end
                        ' <<<"$vm_json" 2>/dev/null || true

                        jq -r '
                          .items[] |
                          .metadata.namespace as $ns |
                          .metadata.name as $vm |
                          (.spec.volumes // [])[] |
                          if has("persistentVolumeClaim") then
                            "\($ns) \($vm) pvc \(.persistentVolumeClaim.claimName)"
                          elif has("dataVolume") then
                            "\($ns) \($vm) dv \(.dataVolume.name)"
                          else
                            empty
                          end
                        ' <<<"$vmi_json" 2>/dev/null || true
                } | sed '/^$/d' | sort -u
        )

        # A stopped/halted VM has no running VMI: its volume is not attached to any
        # node, so it cannot block a node drain, and the "power off" remediation is
        # already satisfied (the finding would be unsatisfiable). Build the set of VMs
        # that have a running instance so stopped/halted VMs can be skipped below.
        local -A vm_has_vmi=()
        while read -r _vmi_ns _vmi_name; do
                [[ -n "$_vmi_name" ]] && vm_has_vmi["$_vmi_ns/$_vmi_name"]=1
        done < <(jq -r '.items[]? | "\(.metadata.namespace) \(.metadata.name)"' <<<"$vmi_json" 2>/dev/null)

        while read -r ns vm vtype vol; do
                [[ -z "$vol" ]] && continue
                [[ -z "${vm_has_vmi["$ns/$vm"]:-}" ]] && continue

                local pvc access_modes migratable sc sc_prov has_rwx is_rwo

                if [[ "$vtype" == "pvc" ]]; then
                        pvc="$vol"
                else
                        pvc=$(jq -r --arg ns "$ns" --arg dv "$vol" '
                          .items[]
                          | select(.metadata.namespace == $ns and .metadata.name == $dv)
                          | .status.claimName // empty
                        ' <<<"$dv_json" 2>/dev/null | head -n1)

                        if [[ -z "$pvc" ]]; then
                                pvc=$(jq -r --arg ns "$ns" --arg dv "$vol" '
                                  .items[]
                                  | select(.metadata.namespace == $ns)
                                  | select(any((.metadata.ownerReferences // [])[]?; .kind == "DataVolume" and .name == $dv))
                                  | .metadata.name
                                ' <<<"$pvc_json" 2>/dev/null | head -n1)
                        fi

                        if [[ -z "$pvc" ]]; then
                                pvc=$(jq -r --arg ns "$ns" --arg dv "$vol" '
                                  .items[]
                                  | select(.metadata.namespace == $ns)
                                  | select((.metadata.annotations["cdi.kubevirt.io/storage.populatedFor"] // "") == $dv
                                           or (.metadata.annotations["cdi.kubevirt.io/dataVolumeName"] // "") == $dv)
                                  | .metadata.name
                                ' <<<"$pvc_json" 2>/dev/null | head -n1)
                        fi

                        [[ -z "$pvc" ]] && pvc="$vol"
                        [[ -z "$pvc" ]] && continue
                fi

                sc=$(jq -r --arg ns "$ns" --arg pvc "$pvc" '
                  .items[]
                  | select(.metadata.namespace == $ns and .metadata.name == $pvc)
                  | .spec.storageClassName // empty
                ' <<<"$pvc_json" 2>/dev/null | head -n1)

                # Skip InfoScale-backed PVCs — handled by check_infoscale_vms_cached.
                local is_infoscale_pvc sc_lc
                is_infoscale_pvc=false
                if [[ -n "${WORKLOAD_SANITY_INFOSCALE_PVC["${ns}/${pvc}"]:-}" ]]; then
                        is_infoscale_pvc=true
                else
                        sc_lc="$(printf '%s' "${sc:-}" | tr '[:upper:]' '[:lower:]')"
                        [[ "$sc_lc" =~ (infoscale|veritas) ]] && is_infoscale_pvc=true
                fi
                [[ "$is_infoscale_pvc" == "true" ]] && continue

                # Skip node-local / hostPath-backed PVCs — handled by check_virtual_machines
                # (which emits the "HostPath storage (node-locked)" finding for these).
                sc_prov=""
                if [[ -n "$sc" ]]; then
                        sc_prov=$(jq -r --arg sc "$sc" '
                                .items[] | select(.metadata.name == $sc) | .provisioner // empty
                        ' <<<"$sc_json" 2>/dev/null | head -n1)
                fi
                if [[ -n "${WORKLOAD_SANITY_NODELOCAL_PVC["${ns}/${pvc}"]:-}" || "$sc_prov" == *hostpath-provisioner* ]]; then
                        continue
                fi

                access_modes=$(jq -r --arg ns "$ns" --arg pvc "$pvc" '
                  [ .items[]
                    | select(.metadata.namespace == $ns and .metadata.name == $pvc)
                    | (.status.accessModes // .spec.accessModes // [])[] ] | unique | join(",")
                ' <<<"$pvc_json" 2>/dev/null | head -n1)
                has_rwx="false"; is_rwo="false"
                case ",${access_modes}," in *,ReadWriteMany,*) has_rwx="true" ;; esac
                case ",${access_modes}," in *,ReadWriteOnce,*|*,ReadWriteOncePod,*) is_rwo="true" ;; esac

                migratable=$(jq -r --arg ns "$ns" --arg vm "$vm" '
                  .items[]
                  | select(.metadata.namespace == $ns and .metadata.name == $vm)
                  | (.status.conditions // [])[]?
                  | select(.type == "LiveMigratable")
                  | .status // empty
                ' <<<"$vmi_json" 2>/dev/null | head -n1)
                if [[ -z "$migratable" ]]; then
                        migratable=$(jq -r --arg ns "$ns" --arg vm "$vm" '
                          .items[]
                          | select(.metadata.namespace == $ns and .metadata.name == $vm)
                          | (.status.conditions // [])[]?
                          | select(.type == "LiveMigratable")
                          | .status // empty
                        ' <<<"$vm_json" 2>/dev/null | head -n1)
                fi

                # Primary rule: an RWO-only disk is non-live-migratable, so the VM is
                # node-bound. accessModes is a SET, not an ordered preference: a PVC
                # that advertises ReadWriteMany can be mounted shared and live-migrated,
                # so it is treated as shared even when it also lists ReadWriteOnce. Flag
                # RWO only when RWX is absent. If the disk IS shared (RWX) but the VMI
                # explicitly reports LiveMigratable=False, that is also node-bound; we
                # require an explicit "False" so a stopped VM (no condition) is not flagged.
                if [[ "$has_rwx" != "true" && "$is_rwo" == "true" ]]; then
                        printf "%s\t%s\t%s\t%s\t%s\n" \
                                "$ns" "$vm" "vm" \
                                "ERROR: Non-InfoScale VM PVC is ReadWriteOnce (PVC: ${pvc}, SC: ${sc:-unknown}, accessModes: ${access_modes:-unknown}): RWO disk is non-live-migratable, VM is node-bound and cannot move on drain/reboot" \
                                "Power off (cold-migrate) the VM before draining its node; PVC access mode cannot be changed after creation, expect downtime" >>"$tmpfile"
                        fail=true
                elif [[ "$migratable" == "False" ]]; then
                        printf "%s\t%s\t%s\t%s\t%s\n" \
                                "$ns" "$vm" "vm" \
                                "ERROR: Non-InfoScale VM is not LiveMigratable (PVC: ${pvc}, SC: ${sc:-unknown}, accessModes: ${access_modes:-unknown}, liveMigratable: ${migratable}): VM cannot live-migrate and is node-bound on drain/reboot" \
                                "Resolve the LiveMigratable=False condition (CPU/host model, non-migratable devices, etc.) before upgrade" >>"$tmpfile"
                        fail=true
                fi

        done <<<"$vm_list"

        if [[ "$fail" == "true" ]]; then
                log_warn "[${RULE_NAME}] Found non-InfoScale RWO / non-LiveMigratable VMs that are node-bound."
                return 1
        fi
        return 0
}
node_is_tolerated() {
        local ns="$1"
        local vm="$2"
        local node="$3"

        local node_json vm_json
        node_json="$(get_manifest_json nodes cluster 2>/dev/null | jq -c --arg node "$node" '.items[] | select(.metadata.name == $node)' 2>/dev/null | head -n1)"
        vm_json="$(get_manifest_json vm namespaced 2>/dev/null | jq -c --arg ns "$ns" --arg vm "$vm" '.items[] | select(.metadata.namespace == $ns and .metadata.name == $vm)' 2>/dev/null | head -n1)"

        [[ -z "$node_json" || -z "$vm_json" ]] && return 1
        node_is_tolerated_json "$node_json" "$vm_json"
}

node_is_tolerated_json() {
        local node_json="$1"
        local vm_json="$2"

        jq -e -n \
        --argjson node "$node_json" \
        --argjson vm "$vm_json" '
        def tolerated($t; $tols):
                any($tols[]?;
                if ((.operator // "Equal") == "Exists") then
                (((.key // "") == "") or (.key == $t.key)) and (((.effect // "") == "") or (.effect == $t.effect))
                else
                (.key == $t.key)
                and (((.effect // "") == "") or (.effect == $t.effect))
                and ((.value // "") == ($t.value // ""))
                end
                );

        ($node.spec.taints // []) as $taints
        | ($vm.spec.template.spec.tolerations // []) as $tols
        | [ $taints[]
                | select(.effect == "NoSchedule" or .effect == "NoExecute")
                | select(tolerated(.; $tols) | not)
                ]
        | length == 0
        ' >/dev/null 2>&1
}

check_virtual_machines()
{
        local tmpfile="$1"
        log_info "[${RULE_NAME}] Checking VirtualMachines workloads for hostPath-backed storage, node-affined placement, and anti-affinity..."

        # Populate the shared cache so the node-local PVC map (hostPath + local PVs) is
        # available here regardless of the order checks run in.
        init_workload_sanity_cache || true

        local vm_json vmi_json dv_json pvc_json sc_json pod_json node_json
        vm_json="$(get_manifest_json vm namespaced 2>/dev/null || echo '{"items":[]}')"
        vmi_json="$(get_manifest_json vmi namespaced 2>/dev/null || echo '{"items":[]}')"
        dv_json="$(get_manifest_json dv namespaced 2>/dev/null || echo '{"items":[]}')"
        # Skip stopped/halted VMs (no running VMI): not attached to any node, so they
        # cannot block a node drain. Build the set of VMs that have a running instance.
        local -A vm_has_vmi=()
        while read -r _vmi_ns _vmi_name; do
                [[ -n "$_vmi_name" ]] && vm_has_vmi["$_vmi_ns/$_vmi_name"]=1
        done < <(jq -r '.items[]? | "\(.metadata.namespace) \(.metadata.name)"' <<<"$vmi_json" 2>/dev/null)
        if [[ "$(jq -r '.items | length' <<<"$vm_json" 2>/dev/null || echo 0)" -eq 0 ]]; then
                log_info "[${RULE_NAME}] No VirtualMachine resources found, skipping."
                return 0
        fi
        pvc_json="$(get_manifest_json pvc namespaced 2>/dev/null || echo '{"items":[]}')"
        sc_json="$(get_manifest_json storageclass cluster 2>/dev/null || echo '{"items":[]}')"
        pod_json="$(get_manifest_json pods namespaced 2>/dev/null || echo '{"items":[]}')"
        node_json="$(get_manifest_json nodes cluster 2>/dev/null || echo '{"items":[]}')"

        local ready_worker_nodes
        ready_worker_nodes=$(jq -r '
                .items[]
                | select((.metadata.labels // {} | has("node-role.kubernetes.io/worker")))
                | select((.status.conditions // []) | any(.type == "Ready" and .status == "True"))
                | .metadata.name
        ' <<<"$node_json" 2>/dev/null | sort -u)

        jq -r '
        .items[] |
        {
          ns: .metadata.namespace,
          name: .metadata.name,

          hasNodeSelector: (
            ((.spec.template.spec.nodeSelector // {}) | length) > 0
          ),

          hasRequiredNodeAffinity: (
            ((.spec.template.spec.affinity.nodeAffinity
              .requiredDuringSchedulingIgnoredDuringExecution
              .nodeSelectorTerms) // [] | length) > 0
          ),

          hasRequiredPodAntiAffinity: (
            ((.spec.template.spec.affinity.podAntiAffinity
              .requiredDuringSchedulingIgnoredDuringExecution) // [] | length) > 0
          ),

          hasRequiredPodAffinity: (
            ((.spec.template.spec.affinity.podAffinity
              .requiredDuringSchedulingIgnoredDuringExecution) // [] | length) > 0
          ),

          tolerations: (.spec.template.spec.tolerations // []),

          volumeRefs: (
            [
              (.spec.template.spec.volumes // [])[]? |
              if has("persistentVolumeClaim") then ("pvc:" + .persistentVolumeClaim.claimName)
              elif has("dataVolume") then ("dv:" + .dataVolume.name)
              elif has("hostDisk") then ("hostdisk:" + (.name // "disk"))
              else empty end
            ] | unique
          )
        } |
        [
          .ns,
          .name,
          (.hasNodeSelector | tostring),
          (.hasRequiredNodeAffinity | tostring),
          (.hasRequiredPodAntiAffinity | tostring),
          ((.tolerations | length) | tostring),
          (.hasRequiredPodAffinity | tostring),
          (.volumeRefs | join(","))
        ] | @tsv
        ' <<<"$vm_json" | while IFS=$'\t' read -r ns vm has_node_selector has_node_affinity has_pod_anti_affinity toler_count has_pod_affinity pvc_list; do
                if is_excluded_namespace "$ns"; then
                        continue
                fi
                # A stopped/halted VM has no running instance: nothing to migrate and it
                # cannot block a node drain, so skip it.
                [[ -z "${vm_has_vmi["$ns/$vm"]:-}" ]] && continue
                local hostpath_match=0
                local nodeconstrained_match=0
                local antiaffinity_match=0
                local podaffinity_match=0
                local hostpath_details=""
                local nodeconstrained_details=""
                local antiaffinity_details=""
                local podaffinity_details=""

                local vm_obj
                vm_obj=$(jq -c --arg ns "$ns" --arg vm "$vm" '
                        .items[] | select(.metadata.namespace == $ns and .metadata.name == $vm)
                ' <<<"$vm_json" 2>/dev/null | head -n1)
                [[ -z "$vm_obj" ]] && continue
                if [[ -n "$pvc_list" ]]; then
                        IFS=',' read -r -a refs <<< "$pvc_list"
                        for ref in "${refs[@]}"; do
                                [[ -z "$ref" ]] && continue

                                local kind="${ref%%:*}"
                                local name="${ref#*:}"
                                local claim="" prov sc sc_prov sel_node

                                [[ -z "$name" ]] && continue

                                # An inline hostDisk volume writes to a path on the node itself —
                                # inherently node-local, with no PVC to resolve.
                                if [[ "$kind" == "hostdisk" ]]; then
                                        hostpath_match=1
                                        if [[ -z "$hostpath_details" ]]; then
                                                hostpath_details="inlineHostDisk=${name}"
                                        else
                                                hostpath_details="${hostpath_details};inlineHostDisk=${name}"
                                        fi
                                        continue
                                fi

                                if [[ "$kind" == "pvc" ]]; then
                                        claim="$name"
                                elif [[ "$kind" == "dv" ]]; then
                                        claim=$(jq -r --arg ns "$ns" --arg dv "$name" '
                                                .items[]
                                                | select(.metadata.namespace == $ns and .metadata.name == $dv)
                                                | .status.claimName // empty
                                        ' <<<"$dv_json" 2>/dev/null | head -n1)
                                fi

                                [[ -z "$claim" ]] && continue

                                sc=$(jq -r --arg ns "$ns" --arg pvc "$claim" '
                                        .items[]
                                        | select(.metadata.namespace == $ns and .metadata.name == $pvc)
                                        | .spec.storageClassName // empty
                                ' <<<"$pvc_json" 2>/dev/null | head -n1)

                                sc_prov=""
                                if [[ -n "$sc" ]]; then
                                        sc_prov=$(jq -r --arg sc "$sc" '
                                                .items[]
                                                | select(.metadata.name == $sc)
                                                | .provisioner // empty
                                        ' <<<"$sc_json" 2>/dev/null | head -n1)
                                fi

                                prov=$(jq -r --arg ns "$ns" --arg pvc "$claim" '
                                        .items[]
                                        | select(.metadata.namespace == $ns and .metadata.name == $pvc)
                                        | .metadata.annotations["volume.kubernetes.io/storage-provisioner"]
                                          // .metadata.annotations["volume.beta.kubernetes.io/storage-provisioner"]
                                          // empty
                                ' <<<"$pvc_json" 2>/dev/null | head -n1)

                                if [[ "$sc_prov" == "kubevirt.io.hostpath-provisioner" || "$prov" == "kubevirt.io.hostpath-provisioner" || -n "${WORKLOAD_SANITY_NODELOCAL_PVC["${ns}/${claim}"]:-}" ]]; then
                                        hostpath_match=1
                                        sel_node=$(jq -r --arg ns "$ns" --arg pvc "$claim" '
                                                .items[]
                                                | select(.metadata.namespace == $ns and .metadata.name == $pvc)
                                                | .metadata.annotations["volume.kubernetes.io/selected-node"] // empty
                                        ' <<<"$pvc_json" 2>/dev/null | head -n1)

                                        if [[ -z "$hostpath_details" ]]; then
                                                hostpath_details="pvc=${claim},sc=${sc},provisioner=${sc_prov:-$prov},selectedNode=${sel_node}"
                                        else
                                                hostpath_details="${hostpath_details};pvc=${claim},sc=${sc},provisioner=${sc_prov:-$prov},selectedNode=${sel_node}"
                                        fi
                                fi
                        done
                fi

                if [[ "$has_pod_anti_affinity" == "true" ]]; then
                        local anti_key=""
                        local anti_val=""
                        local anti_nodes=""
                        local anti_node_count=0
                        local launcher_node=""
                        local candidate_nodes=""

                        launcher_node=$(jq -r --arg ns "$ns" --arg vm "$vm" '
                                .items[]
                                | select(.metadata.namespace == $ns and (.metadata.labels["vm.kubevirt.io/name"] // "") == $vm)
                                | .spec.nodeName // empty
                        ' <<<"$pod_json" 2>/dev/null | head -n1)

                        # Evaluate EVERY required anti-affinity term (not just the first), so a
                        # multi-term rule that collectively covers all nodes is caught. A node is
                        # excluded if it runs any pod matching any term's full labelSelector.
                        anti_nodes=$(jq -r --argjson vm "$vm_obj" '
                                def expr_match($labels; $e):
                                        ($e.operator // "In") as $op
                                        | ($e.key // "") as $k
                                        | ($e.values // []) as $vals
                                        | if $op == "In" then (($labels | has($k)) and ($vals | index($labels[$k]) != null))
                                          elif $op == "Exists" then ($labels | has($k))
                                          elif $op == "NotIn" then ((($labels | has($k)) | not) or ($vals | index($labels[$k]) == null))
                                          elif $op == "DoesNotExist" then (($labels | has($k)) | not)
                                          else true end;
                                def ls_match($labels; $ls):
                                        ($ls != null) and (($ls.matchLabels // {}) | to_entries | all(.key as $k | (($labels | has($k)) and (($labels[$k] | tostring) == (.value | tostring)))))
                                        and (($ls.matchExpressions // []) | all(expr_match($labels; .)));
                                .items as $pods
                                | [ ($vm.spec.template.spec.affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution // [])[]
                                  | .labelSelector as $ls
                                  | $pods[]
                                  | select(ls_match((.metadata.labels // {}); $ls))
                                  | .spec.nodeName // empty
                                ] | unique | .[]
                        ' <<<"$pod_json" 2>/dev/null | sed '/^$/d' | sort -u)

                        candidate_nodes="$ready_worker_nodes"

                        if [[ -n "${anti_nodes:-}" ]]; then
                                candidate_nodes=$(comm -23 \
                                        <(printf "%s\n" "$candidate_nodes" | sed '/^$/d' | sort -u) \
                                        <(printf "%s\n" "$anti_nodes" | sed '/^$/d' | sort -u))
                        fi

                        if [[ -n "${launcher_node:-}" ]]; then
                                candidate_nodes=$(printf "%s\n" "$candidate_nodes" | sed '/^$/d' | grep -vx "$launcher_node" || true)
                        fi

                        anti_node_count=$(printf "%s\n" "$candidate_nodes" | sed '/^$/d' | wc -l | awk '{print $1}')

                        if [[ "$anti_node_count" -eq 0 ]]; then
                                antiaffinity_match=1
                                antiaffinity_details="NodeAvailableAfterDrain=${candidate_nodes:-none},nodeCountAfterDrain=${anti_node_count},singleNodeBound=true"
                        fi
                fi

                if [[ "$has_node_selector" == "true" || "$has_node_affinity" == "true" ]]; then
                        local placement_parts=()
                        local matching_nodes=""
                        local node_count=0
                        local toleration_details=""
                        local tolerated_nodes=""

                        [[ "$has_node_selector" == "true" ]] && placement_parts+=("nodeSelector")
                        [[ "$has_node_affinity" == "true" ]] && placement_parts+=("requiredNodeAffinity")

                        matching_nodes=$(jq -r --argjson vm "$vm_obj" '
                                def expr_match($labels; $expr):
                                        ($expr.operator // "In") as $op
                                        | ($expr.key // "") as $k
                                        | ($expr.values // []) as $vals
                                        | if $op == "In" then (($labels | has($k)) and ($vals | index($labels[$k]) != null))
                                          elif $op == "Exists" then ($labels | has($k))
                                          elif $op == "NotIn" then ((($labels | has($k)) | not) or ($vals | index($labels[$k]) == null))
                                          elif $op == "DoesNotExist" then (($labels | has($k)) | not)
                                          else true end;
                                def selector_match($labels; $sel):
                                        ($sel | to_entries | all(.key as $k | (($labels | has($k)) and (($labels[$k] | tostring) == (.value | tostring)))));
                                def term_match($labels; $term):
                                        (if ((($term.matchExpressions // []) | length) == 0) and ((($term.matchFields // []) | length) == 0) then false else (($term.matchExpressions // []) | all(expr_match($labels; .))) end);
                                def affinity_match($labels; $terms):
                                        if ($terms | length) == 0 then true else any($terms[]; term_match($labels; .)) end;

                                .items[]
                                | select((.metadata.labels // {} | has("node-role.kubernetes.io/worker")))
                                | select((.status.conditions // []) | any(.type == "Ready" and .status == "True"))
                                | . as $n
                                | select(selector_match(($n.metadata.labels // {}); ($vm.spec.template.spec.nodeSelector // {})))
                                | select(affinity_match(($n.metadata.labels // {}); ($vm.spec.template.spec.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms // [])))
                                | .metadata.name
                        ' <<<"$node_json" 2>/dev/null)

                        if [[ -n "$matching_nodes" ]]; then
                                for n in $matching_nodes; do
                                        local node_obj
                                        node_obj=$(jq -c --arg node "$n" '.items[] | select(.metadata.name == $node)' <<<"$node_json" 2>/dev/null | head -n1)
                                        if [[ -n "$node_obj" ]] && node_is_tolerated_json "$node_obj" "$vm_obj"; then
                                                tolerated_nodes+="$n "
                                        fi
                                done
                                matching_nodes=$(echo "$tolerated_nodes" | xargs)
                        fi

                        node_count=0
                        [[ -n "$matching_nodes" ]] && node_count=$(echo "$matching_nodes" | wc -w | awk '{print $1}')
                        toleration_details="tolerations=${toler_count}, toleratedMatchingNodes=${matching_nodes:-none}, toleratedNodeCount=${node_count}"

                        if [[ "$node_count" -le 1 ]]; then
                                nodeconstrained_match=1
                                nodeconstrained_details="placementTypes=$(IFS=,; echo "${placement_parts[*]}"), eligibleNodes=${matching_nodes:-none}, eligibleNodeCount=${node_count}, failoverPossible=$([[ "$node_count" -gt 1 ]] && echo yes || echo no), ${toleration_details}"
                        fi
                fi

                # Required podAffinity (hostname topology): the VM can only live-migrate to a
                # node that also runs a matching pod. If every such node is the one being
                # drained (or none qualifies), the VM has no node that satisfies its affinity.
                # Only hostname-topology terms are evaluated; broader topologies are skipped to
                # avoid false positives (another node in the same zone could still satisfy them).
                if [[ "$has_pod_affinity" == "true" ]]; then
                        local pa_hostname_terms pa_launcher pa_sat_nodes pa_failover pa_count
                        pa_hostname_terms=$(jq -r '
                                [ (.spec.template.spec.affinity.podAffinity.requiredDuringSchedulingIgnoredDuringExecution // [])[]
                                  | select((.topologyKey // "kubernetes.io/hostname") == "kubernetes.io/hostname") ] | length
                        ' <<<"$vm_obj" 2>/dev/null)

                        if [[ "${pa_hostname_terms:-0}" -gt 0 ]]; then
                                pa_launcher=$(jq -r --arg ns "$ns" --arg vm "$vm" '
                                        .items[]
                                        | select(.metadata.namespace == $ns and (.metadata.labels["vm.kubevirt.io/name"] // "") == $vm)
                                        | .spec.nodeName // empty
                                ' <<<"$pod_json" 2>/dev/null | head -n1)

                                pa_sat_nodes=$(jq -r --argjson vm "$vm_obj" '
                                        def expr_match($labels; $e):
                                                ($e.operator // "In") as $op
                                                | ($e.key // "") as $k
                                                | ($e.values // []) as $vals
                                                | if $op == "In" then (($labels | has($k)) and ($vals | index($labels[$k]) != null))
                                                  elif $op == "Exists" then ($labels | has($k))
                                                  elif $op == "NotIn" then ((($labels | has($k)) | not) or ($vals | index($labels[$k]) == null))
                                                  elif $op == "DoesNotExist" then (($labels | has($k)) | not)
                                                  else true end;
                                        def ls_match($labels; $ls):
                                                ($ls != null) and (($ls.matchLabels // {}) | to_entries | all(.key as $k | (($labels | has($k)) and (($labels[$k] | tostring) == (.value | tostring)))))
                                                and (($ls.matchExpressions // []) | all(expr_match($labels; .)));
                                        .items as $pods
                                        | [ ($vm.spec.template.spec.affinity.podAffinity.requiredDuringSchedulingIgnoredDuringExecution // [])[]
                                          | select((.topologyKey // "kubernetes.io/hostname") == "kubernetes.io/hostname")
                                          | .labelSelector as $ls
                                          | $pods[]
                                          | select(ls_match((.metadata.labels // {}); $ls))
                                          | .spec.nodeName // empty
                                        ] | unique | .[]
                                ' <<<"$pod_json" 2>/dev/null | sed '/^$/d' | sort -u)

                                # Restrict satisfying nodes to Ready workers the VM could actually land on.
                                pa_sat_nodes=$(comm -12 \
                                        <(printf "%s\n" "$pa_sat_nodes" | sed '/^$/d' | sort -u) \
                                        <(printf "%s\n" "$ready_worker_nodes" | sed '/^$/d' | sort -u))

                                pa_failover="$pa_sat_nodes"
                                if [[ -n "${pa_launcher:-}" ]]; then
                                        pa_failover=$(printf "%s\n" "$pa_failover" | sed '/^$/d' | grep -vx "$pa_launcher" || true)
                                fi

                                pa_count=$(printf "%s\n" "$pa_failover" | sed '/^$/d' | wc -l | awk '{print $1}')

                                if [[ "$pa_count" -eq 0 ]]; then
                                        podaffinity_match=1
                                        podaffinity_details="satisfyingNodes=${pa_sat_nodes:-none},failoverNodes=${pa_failover:-none},failoverCount=${pa_count},singleNodeBound=true"
                                fi
                        fi
                fi

                local -a observation_parts=()

                if [[ "$hostpath_match" -eq 1 ]]; then
                        observation_parts+=("HostPath storage (node-locked): VM is not live-migratable")
                fi

                if [[ "$nodeconstrained_match" -eq 1 ]]; then
                        observation_parts+=("Insufficient schedulable nodes (0/1) after selector/affinity/toleration filtering")
                fi

                if [[ "$antiaffinity_match" -eq 1 ]]; then
                        observation_parts+=("Anti-affinity blocks all failover nodes")
                fi

                if [[ "$podaffinity_match" -eq 1 ]]; then
                        observation_parts+=("Affinity cannot be satisfied on any failover node")
                fi

                if [[ "${#observation_parts[@]}" -eq 0 ]]; then
                        continue
                fi

                local issue fix_parts_vm=()
                issue=$(IFS='; '; echo "${observation_parts[*]}")
                [[ "$hostpath_match" -eq 1 ]] && fix_parts_vm+=("hostPath data is node-local and cannot be live-migrated; power off (cold-migrate) the VM before draining its node")
                [[ "$nodeconstrained_match" -eq 1 ]] && fix_parts_vm+=("relax nodeSelector/affinity or add worker nodes")
                [[ "$antiaffinity_match" -eq 1 ]] && fix_parts_vm+=("relax podAntiAffinity before upgrade")
                [[ "$podaffinity_match" -eq 1 ]] && fix_parts_vm+=("relax podAffinity or ensure a co-located pod runs on another node before upgrade")
                local fix
                fix=$(IFS='; '; echo "${fix_parts_vm[*]}")

                printf "%s\t%s\t%s\t%s\t%s\n" \
                "$ns" "$vm" "vm" "${issue}" "${fix}" >> "$tmpfile"
        done
}



check_image_registry_infoscale_csi() {
        local tmpfile="$1"

        log_info "[${RULE_NAME}] Checking image-registry deployment PVC backing..."

        init_workload_sanity_cache || return 1

        local registry_ns registry_deploy
        registry_ns="openshift-image-registry"
        registry_deploy="image-registry"

        local pvc_list
        pvc_list="$(jq -r --arg ns "$registry_ns" --arg name "$registry_deploy" '
                .items[]
                | select(.metadata.namespace == $ns and .metadata.name == $name)
                | (.spec.template.spec.volumes // [])[]?
                | select(.persistentVolumeClaim?)
                | .persistentVolumeClaim.claimName
        ' <<<"$WORKLOAD_SANITY_DEPLOYMENT_JSON" 2>/dev/null | sort -u)"

        if [[ -z "$pvc_list" ]]; then
                log_info "[${RULE_NAME}] image-registry deployment not found or no PVC attached; assuming already scaled down or non-PVC configuration"
                return 0
        fi

        local pvc infoscale_count total_count
        local -a infoscale_pvcs=()
        local -a non_infoscale_pvcs=()
        infoscale_count=0
        total_count=0

        while IFS= read -r pvc; do
                [[ -z "$pvc" ]] && continue
                total_count=$((total_count + 1))
                if [[ -n "${WORKLOAD_SANITY_INFOSCALE_PVC["${registry_ns}/${pvc}"]:-}" ]]; then
                        infoscale_count=$((infoscale_count + 1))
                        infoscale_pvcs+=("$pvc")
                else
                        non_infoscale_pvcs+=("$pvc")
                fi
        done <<<"$pvc_list"

        if [[ "$total_count" -eq 0 ]]; then
                return 0
        fi

        if [[ "$infoscale_count" -gt 0 ]]; then
                local pvc_summary
                pvc_summary=$(IFS=','; echo "${infoscale_pvcs[*]:-none}")
                printf "%s\t%s\t%s\t%s\t%s\n" \
                        "$registry_ns" "$registry_deploy" "registry" \
                        "ERROR: image-registry PVC is backed by InfoScale CSI (pvcs=${pvc_summary})" \
                        "Scale down image-registry deployment replicas before upgrade" >>"$tmpfile"
                return 1
        fi

        local pvc_summary
        pvc_summary=$(IFS=','; echo "${non_infoscale_pvcs[*]:-none}")
        log_info "[${RULE_NAME}] image-registry PVC is not backed by InfoScale CSI (pvcs=${pvc_summary})"

        return 0
}

check_pending_pods() {
        local tmpfile="$1"
        local found=false

        # Ensure the pod/replicaset cache is populated so should_ignore_pod_by_owner_kind
        # can resolve ReplicaSet -> Deployment ownership (idempotent; no-op if already ready).
        init_workload_sanity_cache || true

        log_info "[${RULE_NAME}] Checking pods for blocking states (Pending/ContainerCreating/CrashLoopBackOff)..."

        while IFS='|' read -r ns pod phase waiting_reason owner_ref_count owner_ref_kinds kv_hotplug; do
                if is_excluded_pod_namespace "$ns"; then
                        continue
                fi
                [[ -z "${pod}" ]] && continue

                local owner_ref_type="withoutOwnerRef"
                local -a state_reasons=()
                local state_flag="normal"
                local csi_type="non-InfoScale"

                if [[ "${pod}" == virt-launcher-* ]]; then
                        continue
                fi

                if [[ "${owner_ref_count:-0}" =~ ^[0-9]+$ ]] && (( owner_ref_count > 0 )); then
                        owner_ref_type="withOwnerRef"
                fi

                if is_workload_backed_by_infoscale_csi "${ns}" "${pod}" "pod"; then
                        csi_type="InfoScale-CSI"
                        # Do NOT emit the standalone InfoScale-CSI-pod finding for:
                        #  - KubeVirt hotplug-disk pods: the disk belongs to a VM and is assessed
                        #    by the VirtualMachine check; and
                        #  - Deployment/StatefulSet/DaemonSet (and Deployment-owned ReplicaSet)
                        #    pods: the controller recreates/reschedules them during a node drain.
                        # Pods with any OTHER ownerReference, or none (bare), are flagged - they
                        # have no controller to move them. The blocking-state checks below still
                        # run for EVERY pod (including hotplug and controller-managed pods), so a
                        # stuck Pending/ContainerCreating/CrashLoopBackOff pod is never missed.
                        if [[ "${kv_hotplug}" == "true" ]]; then
                                printf "%s\t%s\t%s\t%s\t%s\n" \
                                        "${ns}" "${pod}" "pod" \
                                        "ERROR: InfoScale CSI-backed KubeVirt hotplug-disk pod detected (attachment pod for a VM's hotplugged disk). For an InfoScale-only upgrade, the owning VM must be powered off before the upgrade." \
                                        "Power off the owning VM before the InfoScale upgrade, then power it back on afterward" >>"$tmpfile"
                                found=true
                        elif ! should_ignore_pod_by_owner_kind "${ns}" "${owner_ref_kinds:-}" "${pod}"; then
                                printf "%s\t%s\t%s\t%s\t%s\n" \
                                        "${ns}" "${pod}" "pod" \
                                        "ERROR: InfoScale CSI-backed pod detected (ownerRefType=${owner_ref_type}, ownerRefKinds=${owner_ref_kinds:-none}, phase=${phase:-Unknown}, waitingReason=${waiting_reason:-none})" \
                                        "Scale this workload down (or stop it) before draining/rebooting its node and restore it afterward" >>"$tmpfile"
                                found=true
                        fi
                fi

                if [[ "${phase}" == "Pending" ]]; then
                        state_reasons+=("Pending")
                fi
                if [[ "${waiting_reason}" == *"ContainerCreating"* ]]; then
                        state_reasons+=("ContainerCreating")
                fi
                if [[ "${waiting_reason}" == *"CrashLoopBackOff"* ]]; then
                        state_reasons+=("CrashLoopBackOff")
                fi

                if [[ "${#state_reasons[@]}" -eq 0 ]]; then
                        continue
                fi

                state_flag=$(IFS=','; echo "${state_reasons[*]}")
                printf "%s\t%s\t%s\t%s\t%s\n" \
                        "${ns}" "${pod}" "pod" \
                        "ERROR: Pod detected in blocking state (state=${state_flag}, ownerRefType=${owner_ref_type}, ownerRefKinds=${owner_ref_kinds:-none}, phase=${phase:-Unknown}, waitingReason=${waiting_reason:-none}, csiType=${csi_type})" \
                        "Investigate pod events, scheduling, image pull, storage, and startup dependencies before upgrade" >>"$tmpfile"
                found=true
        done < <(
                get_live_pods_json | jq -r '
                .items[] |
                {
                  ns: .metadata.namespace,
                  pod: .metadata.name,
                  phase: (.status.phase // "Unknown"),
                  waitingReasons: [
                    (.status.initContainerStatuses // [])[],
                    (.status.containerStatuses // [])[]
                  ]
                  | map(.state.waiting.reason? // empty)
                  | unique,
                  ownerRefCount: ((.metadata.ownerReferences // []) | length),
                  ownerRefKinds: [(.metadata.ownerReferences // [])[] | .kind? // empty] | unique,
                  kvHotplug: (((.metadata.labels["kubevirt.io"] // "") == "hotplug-disk") or (any((.metadata.ownerReferences // [])[]?; ((.name // "") | startswith("virt-launcher")))))
                } |
                [
                  .ns,
                  .pod,
                  .phase,
                  ((.waitingReasons | join(",")) // "none"),
                  (.ownerRefCount | tostring),
                  ((.ownerRefKinds | join(",")) // ""),
                  (.kvHotplug | tostring)
                ] | join("|")
                '
        )

        if [[ "${found}" == "true" ]]; then
                log_error "[${RULE_NAME}] Found blocking pods (Pending/ContainerCreating/CrashLoopBackOff) or InfoScale CSI-backed pods (see table)."
                return 1
        fi

        return 0
}

check_vmi_failed_phase() {
        local tmpfile="$1"
        local found=false

        log_info "[${RULE_NAME}] Checking for Failed Virtual Machine Instances..."

        while IFS=$'\t' read -r ns name phase vmi; do
                if is_excluded_namespace "$ns"; then
                        continue
                fi
                [[ -z "${name}" ]] && continue

                if [[ "${phase}" == "Failed" ]]; then
                        printf "%s\t%s\t%s\t%s\t%s\n" \
                                "${ns}" "${name}" "vmi" \
                                "ERROR: VMI in Failed phase (linked to VM: ${vmi:-unknown})" \
                                "Investigate and resolve VMI failure; delete and recreate if necessary" >>"$tmpfile"
                        found=true
                fi
        done < <(
                get_manifest_json vmi namespaced 2>/dev/null | jq -r '
                .items[] |
                [
                  .metadata.namespace,
                  .metadata.name,
                  (.status.phase // "Unknown"),
                  ((.metadata.ownerReferences // [] | map(select(.kind == "VirtualMachine") | .name) | .[0]) // .metadata.labels["kubevirt.io/vm"] // .metadata.labels["vm.kubevirt.io/name"] // .metadata.annotations["kubevirt.io/vm"] // .metadata.annotations["vm.kubevirt.io/name"] // .metadata.name)
                ] | @tsv
                '
        )

        if [[ "${found}" == "true" ]]; then
                log_error "[${RULE_NAME}] Found Failed VMI(s) preventing safe upgrade (see table)."
                return 1
        fi

        return 0
}
run() {
        echo "-----------------------------------------------------------------------------------------------------"
        echo "[${RULE_NAME}]"
        echo "-----------------------------------------------------------------------------------------------------"

        local TMPFILE
        local FAIL=false

        ensure_context || return 1
        collect_preflight_manifests || return 1

        TMPFILE=$(mktemp)
        log_info "[${RULE_NAME}] Collecting workload distribution info..."
        printf "NAMESPACE\tWORKLOAD\tTYPE\tISSUE\tREMEDIATION\n" >"$TMPFILE"
        check_pvc_status "$TMPFILE" || FAIL=true
        check_csi_priority_conflicts "$TMPFILE" || FAIL=true
        check_image_registry_infoscale_csi "$TMPFILE" || FAIL=true
        check_pending_pods "$TMPFILE" || FAIL=true
        check_vmi_failed_phase "$TMPFILE" || FAIL=true
        check_infoscale_vms_cached "$TMPFILE" || FAIL=true
        check_non_infoscale_rwo_vms_cached "$TMPFILE" || FAIL=true
        check_virtual_machines "$TMPFILE" || FAIL=true
        check_native_workloads "$TMPFILE" || FAIL=true

        awk 'NR==1 || $1 !~ /^openshift-/ || $3 == "vm" || $3 == "registry"' "$TMPFILE" >"${TMPFILE}.filtered" && mv "${TMPFILE}.filtered" "$TMPFILE"

        if [ "$(wc -l <"$TMPFILE")" -gt 1 ]; then
                print_workload_constraints_warning "${RULE_NAME}"
                column -t -s $'\t' "$TMPFILE"
                FAIL=true
        fi
        rm -f "$TMPFILE"
        if [[ "$FAIL" == true ]]; then
                log_error "[${RULE_NAME}] Fix the above issues and re-run preflight before upgrading."
                return 1
        fi
        log_info "[${RULE_NAME}] All workloads have multi-node availability"

        return 0


}
