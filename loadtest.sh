#!/bin/bash

# Gossip Protocol Load Test Script
# Sends random updates to nodes and measures propagation time + latency

# Configuration
NUM_UPDATES=${1:-50}        # Number of updates to send
CONCURRENCY=${2:-5}         # Parallel requests
DELAY_MS=${3:-100}          # Delay between batches in ms
NODE_COUNT=${4:-5}          # Number of nodes (5, 7, or 9)

# Build node list based on count
NODES=""
for ((i=1; i<=NODE_COUNT; i++)); do
    PORT=$((8080 + i))
    if [ -z "$NODES" ]; then
        NODES="$PORT"
    else
        NODES="$NODES $PORT"
    fi
done

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
MAGENTA='\033[0;35m'
NC='\033[0m' # No Color

# Temp file for latency data
LATENCY_FILE=$(mktemp)
trap "rm -f $LATENCY_FILE" EXIT

echo ""
echo -e "${BLUE}╔════════════════════════════════════════════════════════╗${NC}"
echo -e "${BLUE}║          GOSSIP PROTOCOL LOAD TEST                     ║${NC}"
echo -e "${BLUE}╠════════════════════════════════════════════════════════╣${NC}"
echo -e "${BLUE}║${NC} Nodes: ${GREEN}$NODE_COUNT${NC}  Updates: ${GREEN}$NUM_UPDATES${NC}  Concurrency: ${GREEN}$CONCURRENCY${NC}"
echo -e "${BLUE}╚════════════════════════════════════════════════════════╝${NC}"
echo ""

# Check if nodes are running
echo -e "${YELLOW}[1/6] Checking node availability...${NC}"
AVAILABLE_NODES=""
for port in $NODES; do
    if curl -s --connect-timeout 2 "http://localhost:$port/health" > /dev/null 2>&1; then
        echo -e "  ✅ Node on port $port is ${GREEN}UP${NC}"
        if [ -z "$AVAILABLE_NODES" ]; then
            AVAILABLE_NODES="$port"
        else
            AVAILABLE_NODES="$AVAILABLE_NODES $port"
        fi
    else
        echo -e "  ❌ Node on port $port is ${RED}DOWN${NC}"
    fi
done

# Update NODES to only available ones
if [ -z "$AVAILABLE_NODES" ]; then
    echo -e "${RED}Error: No nodes are running!${NC}"
    exit 1
fi
NODES="$AVAILABLE_NODES"
ACTUAL_NODE_COUNT=$(echo $NODES | wc -w | tr -d ' ')
echo -e "  📊 Active nodes: ${CYAN}$ACTUAL_NODE_COUNT${NC}"
echo ""

# Generate random string
random_string() {
    LC_ALL=C tr -dc 'a-zA-Z0-9' < /dev/urandom | head -c 16
}

# Get version sum from a node
get_version_sum() {
    curl -s --connect-timeout 2 "http://localhost:$1/state" 2>/dev/null | \
        grep -oE '"version":[0-9]+' | \
        grep -oE '[0-9]+' | \
        awk '{sum+=$1} END {print sum}'
}

# Check if all nodes have converged to expected version
check_convergence() {
    local expected=$1
    for port in $NODES; do
        local sum=$(get_version_sum $port)
        if [ "$sum" != "$expected" ]; then
            return 1
        fi
    done
    return 0
}

# Record start state
echo -e "${YELLOW}[2/6] Recording initial state...${NC}"
FIRST_PORT=$(echo $NODES | awk '{print $1}')
INITIAL_SUM=$(get_version_sum $FIRST_PORT)
EXPECTED_FINAL=$((INITIAL_SUM + NUM_UPDATES))
echo -e "  📊 Initial version sum: ${CYAN}$INITIAL_SUM${NC}"
echo -e "  🎯 Expected final sum: ${CYAN}$EXPECTED_FINAL${NC}"
echo ""

# Send updates with latency tracking
echo -e "${YELLOW}[3/6] Sending $NUM_UPDATES random updates (measuring latency)...${NC}"
START_TIME=$(python3 -c 'import time; print(time.time())')

NODES_ARR=($NODES)
NUM_NODES=${#NODES_ARR[@]}

for ((i=1; i<=NUM_UPDATES; i++)); do
    # Pick random node
    PORT=${NODES_ARR[$((RANDOM % NUM_NODES))]}
    
    # Generate random data
    DATA="LoadTest-$(random_string)-Seq$i"
    
    # Send update with latency measurement (background)
    {
        LATENCY=$(curl -s --connect-timeout 5 -o /dev/null -w "%{time_total}" -X POST "http://localhost:$PORT/update" \
            -H "Content-Type: application/json" \
            -d "{\"data\": \"$DATA\"}" 2>/dev/null)
        echo "$LATENCY" >> "$LATENCY_FILE"
    } &
    
    # Control concurrency
    if (( i % CONCURRENCY == 0 )); then
        wait
        printf "  Progress: %d/%d updates sent...\r" $i $NUM_UPDATES
        sleep $(echo "scale=3; $DELAY_MS/1000" | bc)
    fi
done

wait
SEND_END_TIME=$(python3 -c 'import time; print(time.time())')
SEND_DURATION=$(python3 -c "print(round($SEND_END_TIME - $START_TIME, 3))")

echo -e "  ✅ Sent $NUM_UPDATES updates in ${GREEN}${SEND_DURATION}s${NC}                    "
echo ""

# Measure actual propagation time
echo -e "${YELLOW}[4/6] Measuring gossip propagation time...${NC}"
PROP_START=$(python3 -c 'import time; print(time.time())')
MAX_WAIT=60  # Maximum wait time in seconds
CONVERGED=false

while true; do
    ELAPSED=$(python3 -c "print(round($(python3 -c 'import time; print(time.time())') - $PROP_START, 2))")
    
    if check_convergence $EXPECTED_FINAL; then
        CONVERGED=true
        PROP_TIME=$ELAPSED
        break
    fi
    
    if (( $(echo "$ELAPSED > $MAX_WAIT" | bc -l) )); then
        PROP_TIME=$ELAPSED
        break
    fi
    
    printf "  ⏳ Checking convergence... %.2fs\r" $ELAPSED
    sleep 0.1
done

if $CONVERGED; then
    echo -e "  ✅ Full convergence achieved in ${GREEN}${PROP_TIME}s${NC}                    "
else
    echo -e "  ⚠️  Partial convergence after ${YELLOW}${PROP_TIME}s${NC}                    "
fi
echo ""

# Calculate latency statistics
echo -e "${YELLOW}[5/6] Calculating latency metrics...${NC}"

LATENCY_STATS=$(python3 << EOF
import sys

latencies = []
with open('$LATENCY_FILE', 'r') as f:
    for line in f:
        try:
            latencies.append(float(line.strip()) * 1000)  # Convert to ms
        except:
            pass

if not latencies:
    print("ERROR")
    sys.exit(1)

latencies.sort()
n = len(latencies)

min_lat = min(latencies)
max_lat = max(latencies)
avg_lat = sum(latencies) / n
p50 = latencies[int(n * 0.50)]
p90 = latencies[int(n * 0.90)]
p95 = latencies[int(n * 0.95)]
p99 = latencies[min(int(n * 0.99), n-1)]

print(f"{min_lat:.2f},{max_lat:.2f},{avg_lat:.2f},{p50:.2f},{p90:.2f},{p95:.2f},{p99:.2f}")
EOF
)

if [ "$LATENCY_STATS" == "ERROR" ]; then
    echo -e "  ${RED}Failed to calculate latency stats${NC}"
else
    IFS=',' read -r MIN_LAT MAX_LAT AVG_LAT P50 P90 P95 P99 <<< "$LATENCY_STATS"
    echo -e "  ✅ Latency metrics calculated"
fi
echo ""

# Verify final state
echo -e "${YELLOW}[6/6] Verifying final state...${NC}"
echo ""

echo -e "${BLUE}╔════════════════════════════════════════════════════════╗${NC}"
echo -e "${BLUE}║                 CONVERGENCE RESULTS                    ║${NC}"
echo -e "${BLUE}╚════════════════════════════════════════════════════════╝${NC}"

FINAL_SUM=$(get_version_sum $FIRST_PORT)
echo -e "  📊 Final version sum: ${GREEN}$FINAL_SUM${NC}"
echo -e "  📈 Version increase: ${GREEN}$((FINAL_SUM - INITIAL_SUM))${NC}"
echo ""

# Check each node's state
echo -e "${CYAN}Node State Comparison:${NC}"
FIRST_SUM=""
ALL_SAME=true

for port in $NODES; do
    SUM=$(get_version_sum $port)
    
    if [ -z "$FIRST_SUM" ]; then
        FIRST_SUM=$SUM
    elif [ "$SUM" != "$FIRST_SUM" ]; then
        ALL_SAME=false
    fi
    
    if [ "$SUM" == "$EXPECTED_FINAL" ]; then
        echo -e "  Node :$port → Version Sum: ${GREEN}$SUM ✓${NC}"
    else
        echo -e "  Node :$port → Version Sum: ${YELLOW}$SUM${NC}"
    fi
done

echo ""
if $ALL_SAME && [ "$FIRST_SUM" == "$EXPECTED_FINAL" ]; then
    echo -e "${GREEN}✅ FULL CONVERGENCE: All nodes synchronized!${NC}"
elif $ALL_SAME; then
    echo -e "${YELLOW}⚠️  PARTIAL: Nodes agree but missing some updates${NC}"
else
    echo -e "${RED}❌ DIVERGENCE: Nodes have different states${NC}"
fi

# Calculate throughput
THROUGHPUT=$(python3 -c "print(round($NUM_UPDATES / $SEND_DURATION, 2))")
TOTAL_TIME=$(python3 -c "print(round($SEND_DURATION + $PROP_TIME, 3))")

echo ""
echo -e "${BLUE}╔════════════════════════════════════════════════════════╗${NC}"
echo -e "${BLUE}║                 LATENCY METRICS                        ║${NC}"
echo -e "${BLUE}╠════════════════════════════════════════════════════════╣${NC}"
if [ "$LATENCY_STATS" != "ERROR" ]; then
    printf "${BLUE}║${NC} %-12s ${MAGENTA}%8s ms${NC}  │  %-6s ${MAGENTA}%8s ms${NC}\n" "Min:" "$MIN_LAT" "Max:" "$MAX_LAT"
    printf "${BLUE}║${NC} %-12s ${MAGENTA}%8s ms${NC}  │  %-6s ${MAGENTA}%8s ms${NC}\n" "Average:" "$AVG_LAT" "P50:" "$P50"
    printf "${BLUE}║${NC} %-12s ${MAGENTA}%8s ms${NC}  │  %-6s ${MAGENTA}%8s ms${NC}\n" "P90:" "$P90" "P95:" "$P95"
    printf "${BLUE}║${NC} %-12s ${MAGENTA}%8s ms${NC}\n" "P99:" "$P99"
fi
echo -e "${BLUE}╚════════════════════════════════════════════════════════╝${NC}"

echo ""
echo -e "${BLUE}╔════════════════════════════════════════════════════════╗${NC}"
echo -e "${BLUE}║                 TIMING SUMMARY                         ║${NC}"
echo -e "${BLUE}╠════════════════════════════════════════════════════════╣${NC}"
printf "${BLUE}║${NC} %-22s ${GREEN}%s${NC}\n" "Cluster Size:" "$ACTUAL_NODE_COUNT nodes"
printf "${BLUE}║${NC} %-22s ${GREEN}%s${NC}\n" "Total Updates:" "$NUM_UPDATES"
printf "${BLUE}║${NC} %-22s ${GREEN}%ss${NC}\n" "Send Duration:" "$SEND_DURATION"
printf "${BLUE}║${NC} %-22s ${GREEN}%ss${NC}\n" "Propagation Time:" "$PROP_TIME"
printf "${BLUE}║${NC} %-22s ${GREEN}%ss${NC}\n" "Total Time:" "$TOTAL_TIME"
printf "${BLUE}║${NC} %-22s ${GREEN}%s req/s${NC}\n" "Throughput:" "$THROUGHPUT"
printf "${BLUE}║${NC} %-22s " "Converged:"
if $ALL_SAME && [ "$FIRST_SUM" == "$EXPECTED_FINAL" ]; then
    echo -e "${GREEN}YES${NC}"
else
    echo -e "${YELLOW}PARTIAL${NC}"
fi
echo -e "${BLUE}╚════════════════════════════════════════════════════════╝${NC}"
echo ""
