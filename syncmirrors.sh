#!/bin/bash

#
# Copyright (C) 2024 Nethesis S.r.l.
# SPDX-License-Identifier: GPL-3.0-or-later
#

set -e

#
# Read from standard input a list of image references. Images hosted on
# docker.io and quay.io are copied to ghcr.io/nethserver mirror. Configure
# REGISTRY_AUTH_FILE as documented for `podman login`.
#

if [ ! -f "${REGISTRY_AUTH_FILE:?missing configuration}" ]; then
    echo '{}' > "${REGISTRY_AUTH_FILE}"
fi

jq -r '.[].versions[].labels."org.nethserver.images"' | \
tr -s '[:blank:]' $'\n' | \
sed -En -e 's|^docker\.io/([^/]+):|docker.io/library/\1:|' -e '\#^(docker|quay)\.io/#p' | \
sort | \
uniq | \
podman run --init --rm -i --entrypoint=[] --volume="${REGISTRY_AUTH_FILE}":/tmp/auth.json:z \
docker://quay.io/skopeo/stable:v1.22.3 \
bash -c '
declare -a failed_uploads rows
declare -i found=0 uploaded=0
while read -r image; do
    [[ -z "${image}" ]] && continue
    if [[ "${image}" == *@* ]]; then
        # Skopeo rejects a reference with both a tag and a digest: split them
        name="${image%@*}"
        digest="${image##*@}"
        tag=""
        if [[ "${name##*/}" == *:* ]]; then
            tag="${name##*:}"
            name="${name%:*}"
        fi
        source="${name}@${digest}"
        target="${name}${tag:+:${tag}}"
        [[ -z "${tag}" ]] && target="${source}"
        version="${tag:+${tag}@}${digest:0:19}"
        # Nodes pull by digest: copy all platforms so the mirror keeps the same digest
        copy_args=(--all --preserve-digests)
    else
        name="${image%:*}"
        source="${image}"
        target="${image}"
        version="${image##*:}"
        copy_args=()
    fi
    # Skip if image already exists
    echo -n "${image}" 1>&2
    if ! skopeo inspect --raw "docker://ghcr.io/nethserver/${source}" &>/dev/null ; then
        echo " uploading..." 1>&2
        if skopeo copy "${copy_args[@]}" "docker://${source}" "docker://ghcr.io/nethserver/${target}" 1>&2 ; then
            status="uploaded"
            uploaded+=1
        else
            status="**failed**"
            failed_uploads+=("${image}")
        fi
    else
        echo " found." 1>&2
        status="found"
        found+=1
    fi
    rows+=("| ${name} | ${version} | ${status} |")
done
if [[ ${#failed_uploads[@]} -gt 0 ]]; then
    echo "ERROR: skopeo copy failed ${#failed_uploads[@]} time(s)" 1>&2
    printf "\n### Sync registry mirrors failed\n\n"
    printf "Check the package settings of the following ghcr.io/nethserver items:\n\n"
    printf "* %s\n" "${failed_uploads[@]}"
    printf "\nGrant them write access for repository ns8-repomd.\n"
else
    printf "\n### Sync registry mirrors ok\n"
fi
printf "\nMirror images: %d found, %d uploaded, %d failed.\n\n" "${found}" "${uploaded}" "${#failed_uploads[@]}"
printf "| Image | Version | Status |\n"
printf "|---|---|---|\n"
printf "%s\n" "${rows[@]}"
[[ ${#failed_uploads[@]} -eq 0 ]]
'
