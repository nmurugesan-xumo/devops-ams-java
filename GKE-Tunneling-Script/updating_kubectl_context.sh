#!/bin/bash

read -p "Enter GCP region/zone (e.g., us-central1-a): " region
read -p "Enter GCP project ID: " project

clusters=$(gcloud container clusters list --project="$project" --zone="$region" --format="value(name)")
if [[ -z "$clusters" ]]; then
  echo "No clusters found in $region for project $project."
  exit 1
fi

for cluster in $clusters; do
  # Remove everything after the last '-' (including the '-')
  base_name="${cluster%-*}"

  # Split base_name into array by '-'
  IFS='-' read -ra parts <<< "$base_name"

  # Remove any part containing 'private'
  filtered_parts=()
  for part in "${parts[@]}"; do
    if [[ "$part" != *private* ]]; then
      filtered_parts+=("$part")
    fi
  done

  # Find if 'dev', 'prod', or 'uar' is present and not at the front
  if [[ "${filtered_parts[0]}" != "dev" && "${filtered_parts[0]}" != "prod" && "${filtered_parts[0]}" != "uat" ]]; then
    context_name=""
    for i in "${!filtered_parts[@]}"; do
      if [[ "${filtered_parts[$i]}" == "dev" || "${filtered_parts[$i]}" == "prod" || "${filtered_parts[$i]}" == "uat" ]]; then
        # Swap to front
        context_name="${filtered_parts[$i]}"
        for j in "${!filtered_parts[@]}"; do
          if [[ $j -ne $i ]]; then
            context_name="$context_name-${filtered_parts[$j]}"
          fi
        done
        break
      fi
    done
    # If not found, just use filtered base_name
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
  echo "updated new context $context_name"
done