#!/bin/bash

read -p "Enter kubectl context: " context
read -p "Port-forward to service or pod? (service/pod): " type
read -p "Enter service name (for service) or deployment name (for pod): " name
read -p "Enter local port: " local_port
read -p "Enter namespace (default: default): " namespace
namespace="${namespace:-default}"

if [[ "$type" == "service" ]]; then
  remote_port=$(kubectl --context="$context" -n "$namespace" get svc "$name" -o jsonpath='{.spec.ports[0].port}')
  if [[ -z "$remote_port" ]]; then
    echo "Could not find port for service '$name' in namespace '$namespace' with context '$context'."
    exit 1
  fi
  echo "Running: kubectl --context=$context port-forward svc/$name $local_port:$remote_port -n $namespace"
  kubectl --context="$context" port-forward "svc/$name" "$local_port:$remote_port" -n "$namespace"
else
  # Get pods for the deployment
  pods=($(kubectl --context="$context" -n "$namespace" get pods -l app="$name" -o jsonpath='{.items[*].metadata.name}'))
  if [[ ${#pods[@]} -eq 0 ]]; then
    # Try matching deployment name in pod names if label doesn't work
    pods=($(kubectl --context="$context" -n "$namespace" get pods --no-headers | awk "/$name/ {print \$1}"))
  fi
  if [[ ${#pods[@]} -eq 0 ]]; then
    echo "No pods found for deployment or label '$name' in namespace '$namespace'."
    exit 1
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
    exit 1
  fi

  echo "Running: kubectl --context=$context port-forward $pod $local_port:$remote_port -n $namespace"
  kubectl --context="$context" port-forward "$pod" "$local_port:$remote_port" -n "$namespace"
fi
