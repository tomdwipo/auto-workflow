#!/bin/bash
INPUT=$(cat)
TIMESTAMP=$(date '+%Y-%m-%dT%H:%M:%S')
echo "[$TIMESTAMP] $INPUT" >> /tmp/auto-workflow/events.log
exit 0
