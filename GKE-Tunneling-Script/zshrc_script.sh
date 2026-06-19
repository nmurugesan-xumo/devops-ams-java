# Proxy tunnel functions for bastion

DEFAULT_PROJECT="xumo-ovp-ng"
DEFAULT_LOCAL_PORT=8888
REMOTE_PORT=8888
DEFAULT_K8S_PORT=6443
LABEL_FILTER="labels.app=bastion labels.team=devops"

# # Trust the macOS system CA bundle (includes corporate CAs deployed via MDM/profiles).
# # This fixes SSL: CERTIFICATE_VERIFY_FAILED errors when gcloud uses IAP tunneling
# # through a corporate SSL-inspecting proxy.
# if [[ -f /etc/ssl/cert.pem ]]; then
#     export CLOUDSDK_CORE_CUSTOM_CA_CERTS_FILE=/etc/ssl/cert.pem
# fi

get_zone() {
    echo "Select a region:"
    echo "  1) us-central1-a  (us-central)"
    echo "  2) us-east4-a     (east)"
    echo "  3) europe-west1-b (eu)"
    echo "  4) Enter custom zone"
    read "choice?Enter selection [1-4, default: 1]: "
    [[ -z "$choice" ]] && choice=1
    case "$choice" in
        1) ZONE="us-central1-a" ;;
        2) ZONE="us-east4-a" ;;
        3) ZONE="europe-west1-b" ;;
        4)
            read "ZONE?Enter custom zone (e.g. us-central1-a): "
            if [[ -z "$ZONE" ]]; then
                echo "Zone cannot be empty."
                return 1
            fi
            ;;
        *) echo "Invalid selection. Please enter 1, 2, 3, or 4."; return 1 ;;
    esac
}

get_project() {
    local projects=("$DEFAULT_PROJECT" "xumo-ams-prod-1045197")
    echo "Select a GCP project:"
    for i in {1..${#projects[@]}}; do
        echo "  $i) ${projects[$i]}"
    done
    local custom_idx=$(( ${#projects[@]} + 1 ))
    echo "  $custom_idx) Enter custom project name"
    read "choice?Enter selection [1-$custom_idx, default: 1]: "
    [[ -z "$choice" ]] && choice=1
    if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#projects[@]} )); then
        PROJECT="${projects[$choice]}"
    elif [[ "$choice" == "$custom_idx" ]]; then
        read "input_project?Enter GCP project name (default: $DEFAULT_PROJECT): "
        if [[ -n "$input_project" && ! "$input_project" =~ ^[a-zA-Z0-9_-]+$ ]]; then
            echo "Invalid project name. Only letters, numbers, dash, and underscore allowed."
            return 1
        fi
        PROJECT="${input_project:-$DEFAULT_PROJECT}"
    else
        echo "Invalid selection."
        return 1
    fi
}

get_instance_name() {
 unset_proxy_env

 INSTANCE=$(gcloud compute instances list \
   --project="$PROJECT" \
   --zones="$ZONE" \
   --filter="$LABEL_FILTER AND status=RUNNING" \
   --format="value(name)" | head -n 1)

 if [[ -z "$INSTANCE" ]]; then
   echo "No RUNNING bastion instance found in $ZONE."
   return 1
 fi

 echo "Using instance: $INSTANCE"
}


validate_port() {
    local port="$1"
    if ! [[ "$port" =~ ^[0-9]+$ ]] || (( port < 1 )) || (( port > 65535 )); then
        echo "Invalid port: $port. Must be a number between 1 and 65535."
        return 1
    fi
    if lsof -iTCP:"$port" -sTCP:LISTEN -t >/dev/null 2>&1; then
        echo "Port $port is already in use. Please enter a different port."
        return 2
    fi
}

start_proxy() {
    get_zone || return 1
    get_project || return 1
    get_instance_name || return 1
    local port="$1"
    if [[ -z "$port" ]]; then
        read "port?Enter local port to use for proxy (default: $DEFAULT_LOCAL_PORT): "
        [[ -z "$port" ]] && port="$DEFAULT_LOCAL_PORT"
    fi
    while true; do
        validate_port "$port"
        local result=$?
        if [[ $result -eq 0 ]]; then
            break
        elif [[ $result -eq 2 ]]; then
            read "port?Port $port is in use. Enter a different local port (default: $DEFAULT_LOCAL_PORT): "
            [[ -z "$port" ]] && port="$DEFAULT_LOCAL_PORT"
        else
            return 1
        fi
    done
    gcloud compute ssh --zone "$ZONE" "$INSTANCE" --project "$PROJECT" -- -o StrictHostKeyChecking=no -L${port}:localhost:${REMOTE_PORT} -N -q -f
    export HTTP_PROXY="localhost:${port}"
    export HTTPS_PROXY="localhost:${port}"
    echo "Proxy started. HTTP_PROXY and HTTPS_PROXY set to localhost:${port}"
}

stop_proxy() {
    local port="$1"
    if [[ -z "$port" ]]; then
        read "port?Enter local port to use for proxy (default: $DEFAULT_LOCAL_PORT): "
        [[ -z "$port" ]] && port="$DEFAULT_LOCAL_PORT"
    fi
    local tunnel_pattern="-L${port}:localhost:${REMOTE_PORT}"
    local pid
    pid=$(ps aux | grep "[s]sh.*$tunnel_pattern" | awk '{print $2}')
    if [[ -n "$pid" ]]; then
        kill $pid
        echo "SSH tunnel (PID $pid) killed."
    else
        echo "No SSH tunnel found."
    fi
    unset_proxy_env
    echo "Proxy stopped. HTTP_PROXY and HTTPS_PROXY unset."
}

set_proxy_env() {
    local port="$1"
    if [[ -z "$port" ]]; then
        read "port?Enter local port to use for HTTP_PROXY/HTTPS_PROXY (default: $DEFAULT_LOCAL_PORT): "
        [[ -z "$port" ]] && port="$DEFAULT_LOCAL_PORT"
    fi
    export HTTP_PROXY="localhost:${port}"
    export HTTPS_PROXY="localhost:${port}"
    echo "HTTP_PROXY and HTTPS_PROXY set to localhost:${port} (no tunnel started)"
}

unset_proxy_env() {
    unset HTTP_PROXY
    unset HTTPS_PROXY
    echo "HTTP_PROXY and HTTPS_PROXY unset (no tunnel affected)"
}

# Start a direct SSH tunnel from localhost:$port -> bastion -> K8s API server:443
# This bypasses the need for any proxy software on the bastion.
kubectl_tunnel() {
    get_zone || return 1
    get_project || return 1
    get_instance_name || return 1

    # Detect K8s API server IP from current kubeconfig
    local k8s_server k8s_api_ip confirm
    k8s_server=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}' 2>/dev/null)
    k8s_api_ip=$(echo "$k8s_server" | sed -E 's|^https?://||' | cut -d: -f1)

    if [[ -z "$k8s_api_ip" ]]; then
        read "k8s_api_ip?Enter K8s API server IP (e.g. 10.150.0.2): "
    else
        echo "Detected K8s API server from kubeconfig: $k8s_api_ip"
        read "confirm?Use $k8s_api_ip? [Y/n]: "
        if [[ "$confirm" =~ ^[Nn] ]]; then
            read "k8s_api_ip?Enter K8s API server IP: "
        fi
    fi

    if [[ -z "$k8s_api_ip" ]]; then
        echo "K8s API server IP is required."
        return 1
    fi

    local port="$DEFAULT_K8S_PORT"
    while true; do
        validate_port "$port"
        local result=$?
        if [[ $result -eq 0 ]]; then
            break
        elif [[ $result -eq 2 ]]; then
            read "port?Port $port is in use. Enter a different local port (default: $DEFAULT_K8S_PORT): "
            [[ -z "$port" ]] && port="$DEFAULT_K8S_PORT"
        else
            return 1
        fi
    done

    # Save state for stop_kubectl_tunnel to restore
    export KUBECTL_TUNNEL_ORIG_SERVER="$k8s_server"
    export KUBECTL_TUNNEL_PORT="$port"
    export KUBECTL_TUNNEL_CLUSTER=$(kubectl config view --minify -o jsonpath='{.clusters[0].name}' 2>/dev/null)

 #KUBECTL_TUNNEL_CLUSTER print
    echo "KUBECTL_TUNNEL_CLUSTER: $KUBECTL_TUNNEL_CLUSTER"
    # Open direct port forward: localhost:$port -> bastion -> k8s_api_ip:443
    # StrictHostKeyChecking is not needed: IAP authenticates the VM identity via Google
    gcloud compute ssh --zone "$ZONE" "$INSTANCE" --project "$PROJECT" \
        --tunnel-through-iap \
        -- -L${port}:${k8s_api_ip}:443 -N -q -f

    # Patch kubeconfig to point to the local tunnel endpoint.
    # --insecure-skip-tls-verify is required because:
    #   1. The cert is issued for the private IP (e.g. 10.150.0.2), not localhost.
    #   2. Older GKE clusters use non-RFC-5280-compliant certs that Go's TLS rejects.
    # This is safe here: IAP authenticates the full path; traffic never leaves Google's
    # infrastructure unencrypted. --tls-server-name is also set for compliant certs.
    kubectl config set-cluster "$KUBECTL_TUNNEL_CLUSTER" \
        --server="https://localhost:${port}" \
        --tls-server-name="${k8s_api_ip}" \
        --insecure-skip-tls-verify=true

    # Proxy env must be unset so kubectl connects directly to the tunnel
    unset HTTP_PROXY HTTPS_PROXY

    echo "K8s tunnel started: localhost:${port} -> bastion -> ${k8s_api_ip}:443"
    echo "Run 'stop_kubectl_tunnel' to kill the tunnel and restore kubeconfig."
}

# Kill the K8s tunnel and restore the original kubeconfig server URL
stop_kubectl_tunnel() {
    local port="${KUBECTL_TUNNEL_PORT:-$DEFAULT_K8S_PORT}"
    local tunnel_pattern="-L${port}:"
    local pid
    pid=$(ps aux | grep "[s]sh.*$tunnel_pattern" | awk '{print $2}')
    if [[ -n "$pid" ]]; then
        kill $pid
        echo "K8s SSH tunnel (PID $pid) killed."
    else
        echo "No K8s SSH tunnel found on port $port."
    fi

    if [[ -n "$KUBECTL_TUNNEL_ORIG_SERVER" && -n "$KUBECTL_TUNNEL_CLUSTER" ]]; then
        kubectl config set-cluster "$KUBECTL_TUNNEL_CLUSTER" \
            --server="$KUBECTL_TUNNEL_ORIG_SERVER"
        kubectl config unset "clusters.${KUBECTL_TUNNEL_CLUSTER}.insecure-skip-tls-verify" 2>/dev/null || true
        kubectl config unset "clusters.${KUBECTL_TUNNEL_CLUSTER}.tls-server-name" 2>/dev/null || true
        echo "Restored kubeconfig server to $KUBECTL_TUNNEL_ORIG_SERVER"
    fi

    unset KUBECTL_TUNNEL_ORIG_SERVER KUBECTL_TUNNEL_PORT KUBECTL_TUNNEL_CLUSTER
    echo "K8s tunnel stopped."
}

set_gke_contexts() {
  # Use -ic to force interactive mode for Bash so read -p works in Zsh
  bash -ic '
echo "Select a GCP region/zone:"
echo "  1) us-central1-a"
echo "  2) us-east4-a"
echo "  3) europe-west1-b"
echo "  4) Enter custom zone"
read -p "Enter selection [1-4, default: 1]: " region_choice
region_choice="${region_choice:-1}"
case "$region_choice" in
    1) region="us-central1-a" ;;
    2) region="us-east4-a" ;;
    3) region="europe-west1-b" ;;
    4) read -p "Enter GCP region/zone (e.g., us-central1-a): " region ;;
    *) echo "Invalid selection."; exit 1 ;;
esac

echo "Select a GCP project:"
echo "  1) xumo-ovp-ng (default)"
echo "  2) xumo-ams-prod-1045197"
echo "  3) Enter custom project ID"
read -p "Enter selection [1-3, default: 1]: " project_choice
project_choice="${project_choice:-1}"
case "$project_choice" in
    1) project="xumo-ovp-ng" ;;
    2) project="xumo-ams-prod-1045197" ;;
    3) read -p "Enter GCP project ID: " project ;;
    *) echo "Invalid selection."; exit 1 ;;
esac

if [[ -z "$region" || -z "$project" ]]; then
  echo "Both region and project must be provided."
  exit 1
fi

clusters=$(gcloud container clusters list --project="$project" --zone="$region" --format="value(name)")
if [[ -z "$clusters" ]]; then
  echo "No clusters found in $region for project $project."
  exit 1
fi

for cluster in $clusters; do
  base_name="${cluster%-*}"
  IFS="-" read -ra parts <<< "$base_name"
  filtered_parts=()
  for part in "${parts[@]}"; do
    if [[ "$part" != *private* ]]; then
      filtered_parts+=("$part")
    fi
  done
  if [[ "${filtered_parts[0]}" != "dev" && "${filtered_parts[0]}" != "prod" && "${filtered_parts[0]}" != "uat" ]]; then
    context_name=""
    for i in "${!filtered_parts[@]}"; do
      if [[ "${filtered_parts[$i]}" == "dev" || "${filtered_parts[$i]}" == "prod" || "${filtered_parts[$i]}" == "uat" ]]; then
        context_name="${filtered_parts[$i]}"
        for j in "${!filtered_parts[@]}"; do
          if [[ $j -ne $i ]]; then
            context_name="$context_name-${filtered_parts[$j]}"
          fi
        done
        break
      fi
    done
    context_name="${context_name:-$(IFS=-; echo "${filtered_parts[*]}")}"
  else
    context_name="$(IFS=-; echo "${filtered_parts[*]}")"
  fi
  if [[ "$context_name" =~ (.*)-central([0-9]+)$ ]]; then
    context_name="${BASH_REMATCH[1]}${BASH_REMATCH[2]}"
  elif [[ "$context_name" =~ (.*)-east([0-9]+)$ ]]; then
    context_name="${BASH_REMATCH[1]}${BASH_REMATCH[2]}"
  fi
  cluster_name="gke_${project}_${region}_${cluster}"
  echo "kubectl config set-context \"$context_name\" --cluster=\"$cluster_name\" --user=\"$cluster_name\""
  # Uncomment the next line to actually set the context:
  echo "Deleting old context $context_name from kube config file"
  kubectl config delete-context "$context_name"
  echo "Deleted old context $context_name from kube config file"
  echo "Setting new context $context_name"
  kubectl config set-context "$context_name" --cluster="$cluster_name" --user="$cluster_name"
  echo "Set new context $context_name"
done
'
}

kube_port_forward() {
  read "context?Enter kubectl context: "
  read "type?Port-forward to service or pod? (service/pod): "
  read "name?Enter service name (for service) or deployment name (for pod): "
  local port="$1"
  if [[ -z "$port" ]]; then
        read "port?Enter local port to use for port forwarding: "
        [[ -z "$port" ]] 
  fi
  while true; do
        validate_port "$port"
        local result=$?
        if [[ $result -eq 0 ]]; then
            break
        elif [[ $result -eq 2 ]]; then
            read "port?Port $port is in use. Enter a different local port for port forwarding: "
            [[ -z "$port" ]]
        else
            return 1
        fi
  done 
  read "namespace?Enter namespace (default: default): "
  namespace="${namespace:-default}"

  if [[ "$type" == "service" ]]; then
    remote_port=$(kubectl --context="$context" -n "$namespace" get svc "$name" -o jsonpath='{.spec.ports[0].port}')
    if [[ -z "$remote_port" ]]; then
      echo "Could not find port for service '$name' in namespace '$namespace' with context '$context'."
      return 1
    fi
    echo "Running: kubectl --context=$context port-forward svc/$name $port:$remote_port -n $namespace &"
    kubectl --context="$context" port-forward "svc/$name" "$port:$remote_port" -n "$namespace" > /dev/null 2>&1 &
    echo "use http://localhost:$port to access the service"
  else
    # Get pods for the deployment
    pods=($(kubectl --context="$context" -n "$namespace" get pods -l app="$name" -o jsonpath='{.items[*].metadata.name}'))
    if [[ ${#pods[@]} -eq 0 ]]; then
      # Try matching deployment name in pod names if label doesn't work
      pods=($(kubectl --context="$context" -n "$namespace" get pods --no-headers | awk "/$name/ {print \$1}"))
    fi
    if [[ ${#pods[@]} -eq 0 ]]; then
      echo "No pods found for deployment or label '$name' in namespace '$namespace'."
      return 1
    fi

    echo "Available pods:"
    select pod in "${pods[@]}"; do
      if [[ -n "$pod" ]]; then
        break
      else
        echo "Invalid selection."
      fi
    done

    # Get the first container port from the selected pod
    remote_port=$(kubectl --context="$context" -n "$namespace" get pod "$pod" -o jsonpath='{.spec.containers[0].ports[0].containerPort}')
    if [[ -z "$remote_port" ]]; then
      echo "Could not find a container port for pod '$pod'."
      return 1
    fi

    echo "Running: kubectl --context=$context port-forward $pod $port:$remote_port -n $namespace &"
    kubectl --context="$context" port-forward "$pod" "$port:$remote_port" -n "$namespace" > /dev/null 2>&1 &
    echo "use http://localhost:$port to access the pod"
  fi
}

stop_port_forward() {
  local ports_input
  read "ports_input?Enter local port(s) to stop port-forward process (comma-separated): "
  if [[ -z "$ports_input" ]]; then
    echo "At least one port is required."
    return 1
  fi
  
  # Split the comma-separated list into an array
  IFS=',' read -A port_array <<< "$ports_input"
  
  for port in "${port_array[@]}"; do
    # Trim whitespace
    port=$(echo "$port" | xargs)
    
    if ! [[ "$port" =~ ^[0-9]+$ ]]; then
      echo "Skipping invalid port: $port"
      continue
    fi
    
    local pids
    pids=$(lsof -iTCP:"$port" -sTCP:LISTEN -t)
    if [[ -z "$pids" ]]; then
      echo "No process found listening on port $port."
      continue
    fi
    echo "Killing process(es) on port $port: $pids"
    kill -9 $pids
    echo "Stopped port-forward on port $port."
  done
}

reset_gcloud() {
    echo "--- Revoking all gcloud credentials ---"
    gcloud auth revoke --all 2>/dev/null || true
    gcloud auth application-default revoke 2>/dev/null || true

    echo "--- Removing gcloud-generated SSH keys ---"
    rm -f ~/.ssh/google_compute_engine \
           ~/.ssh/google_compute_engine.pub \
           ~/.ssh/google_compute_known_hosts

    echo "--- Clearing gcloud configuration ---"
    gcloud config unset core/account 2>/dev/null || true
    gcloud config unset core/project 2>/dev/null || true

    echo "--- Re-authenticating with gcloud ---"
    gcloud auth login --update-adc

    echo "--- Setting default project ---"
    gcloud config set project "$DEFAULT_PROJECT"

    echo "--- Generating fresh SSH keys for Compute Engine ---"
    gcloud compute config-ssh --project="$DEFAULT_PROJECT"

    echo "Done. Run start_proxy to reconnect."
}