#!/bin/bash

# Starts each container whose last start failed. Runs every minute from
# start-failed-containers.timer on the Docker LXC.
#
# Docker restarts a container that exits, but not one that never started. At
# boot, a container with an NFS volume fails to start when the LXC has no
# lease yet or the NAS is still booting, and stays down. Docker sets
# State.Error only when a start fails, never on a manual stop, so a container
# you stopped yourself is never started here.

PATH=/usr/bin:/bin:/usr/sbin:/sbin

failed_containers() {
    docker ps -a --filter status=exited --filter status=created --format '{{.Names}}' |
        xargs -r docker inspect -f '{{if and .State.Error (ne .HostConfig.RestartPolicy.Name "no")}}{{.Name}}{{end}}' |
        sed -n 's|^/||p'
}

for name in $(failed_containers); do
    if docker start "$name" > /dev/null 2>&1; then
        logger -t start-failed-containers "started $name"
    else
        logger -t start-failed-containers "could not start $name: $(docker inspect -f '{{.State.Error}}' "$name")"
    fi
done
