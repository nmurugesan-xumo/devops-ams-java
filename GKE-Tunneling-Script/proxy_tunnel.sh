#!/bin/bash

DEFAULT_PROJECT="xumo-ovp-ng"
DEFAULT_LOCAL_PORT=8888
REMOTE_PORT=8888
SSH_USER="nmurugesan_xumo_com"

# Hardcoded labels
LABEL_FILTER="labels.app=bastion labels.team=devops"

# Function to prompt for region and set ZONE
get_zone() {
    local region
    read -p "Enter region (us-central/us-east/eu): " region
    case "$region" in
        us-central)
            ZONE="us-central1-a"
            ;;
        us-east)
            ZONE="us-east4-a"
            ;;
        eu)
            ZONE="europe-west1-b"
            ;;
        *)
            echo "Invalid region. Please enter one of: us-central, us-east, eu"
            exit 1
            ;;
    esac
}

# Function to prompt for project and set PROJECT
get_project() {
    read -p "Enter GCP project (default: $DEFAULT_PROJECT): " input_project
    if [[ -n "$input_project" && ! "$input_project" =~ ^[a-zA-Z0-9_-]+$ ]]; then
        echo "Invalid project name. Only letters, numbers, dash, and underscore allowed."
        exit 1
    fi
    PROJECT="${input_project:-$DEFAULT_PROJECT}"
}

# Retrieve instance name using hardcoded labels
get_instance_name() {
    INSTANCE=$(gcloud compute instances list \
        --project="$PROJECT" \
        --zones="$ZONE" \
        --filter="$LABEL_FILTER" \
        --format="value(name)" | head -n 1)
    if [[ -z "$INSTANCE" ]]; then
        echo "No instance found with labels app=bastion and team=devops in $ZONE."
        exit 1
    fi
    echo "Using instance: $INSTANCE"
}


# Validate port is a number between 1 and 65535
validate_port() {
    local port="$1"
    if ! [[ "$port" =~ ^[0-9]+$ ]] || [ "$port" -lt 1 ] || [ "$port" -gt 65535 ]; then
        echo "Invalid port: $port. Must be a number between 1 and 65535."
        exit 1
    fi
}

# Start SSH tunnel and set proxy env
start_proxy() {
    get_zone
    get_project
    unset_proxy_env
    get_instance_name
    local port="${1:-$DEFAULT_LOCAL_PORT}"
    validate_port "$port"
    gcloud compute ssh --zone "$ZONE" "${SSH_USER}@${INSTANCE}" --project "$PROJECT" --tunnel-through-iap -- -L${port}:localhost:${REMOTE_PORT} -N -f
    export HTTP_PROXY="localhost:${port}"
    export HTTPS_PROXY="localhost:${port}"
    echo "Proxy started. HTTP_PROXY and HTTPS_PROXY set to localhost:${port}"
}

# Kill SSH tunnel and unset proxy env
stop_proxy() {
    local port="${1:-$DEFAULT_LOCAL_PORT}"
    validate_port "$port" || return 1
    local tunnel_pattern="-L${port}:localhost:${REMOTE_PORT}"
    local pid
    pid=$(ps aux | grep "[s]sh.*$tunnel_pattern" | awk '{print $2}')
    if [ -n "$pid" ]; then
        kill $pid
        echo "SSH tunnel (PID $pid) killed."
    else
        echo "No SSH tunnel found."
    fi
    unset HTTP_PROXY
    unset HTTPS_PROXY
    echo "Proxy stopped. HTTP_PROXY and HTTPS_PROXY unset."
}

# Only set proxy env
set_proxy_env() {
    local port="${1:-$DEFAULT_LOCAL_PORT}"
    validate_port "$port"
    export HTTP_PROXY="localhost:${port}"
    export HTTPS_PROXY="localhost:${port}"
    echo "HTTP_PROXY and HTTPS_PROXY set to localhost:${port} (no tunnel started)"
}

# # Only unset proxy env
unset_proxy_env() {
    unset HTTP_PROXY
    unset HTTPS_PROXY
    echo "HTTP_PROXY and HTTPS_PROXY unset (no tunnel affected)"
}

# Main logic
ACTION="$1 $2"
PORT_ARG="$3"

case "$ACTION" in
    "start proxy")
        start_proxy "$PORT_ARG"
        ;;
    "stop proxy")
        stop_proxy "$PORT_ARG"
        ;;
    "set proxy")
        set_proxy_env "$PORT_ARG"
        ;;
    "unset proxy")
        unset_proxy_env
        ;;
    *)
        echo "Usage: $0 'start proxy' [local_port] | 'stop proxy' [local_port] | 'set proxy' [local_port] | 'unset proxy'"
        ;;
esac