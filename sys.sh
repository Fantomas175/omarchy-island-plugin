#!/bin/bash
# CPU counters, memory use and network byte totals, for the island's system glance.
read -r _ u n s i io irq sirq st _ < /proc/stat
echo "cpu=$((u+n+s+i+io+irq+sirq+st)) $((i+io))"
awk '/MemTotal/{t=$2}/MemAvailable/{a=$2}END{printf "mem=%d\n",(t-a)*100/t}' /proc/meminfo
awk 'NR>2 && $1!="lo:"{rx+=$2;tx+=$10}END{print "net=" rx+0 " " tx+0}' /proc/net/dev
