#!/bin/bash

# Gossip Protocol Benchmark Script
# Tests different cluster sizes and fanout values

set -e

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
MAGENTA='\033[0;35m'
NC='\033[0m'

# Test parameters
UPDATES=100
CONCURRENCY=10
DELAY=30

# Results file
RESULTS_FILE="benchmark_results.csv"

echo "Cluster,Fanout,Throughput,SendTime,PropTime,TotalTime,P50,P99,Converged" > "$RESULTS_FILE"

# Function to generate docker-compose with specific fanout
generate_compose() {
    local nodes=$1
    local fanout=$2
    local file="docker-compose-benchmark.yml"
    
    cat > "$file" << 'HEADER'
version: '3.8'

services:
HEADER

    # Generate all peer addresses
    local all_peers=""
    for ((i=1; i<=nodes; i++)); do
        if [ -z "$all_peers" ]; then
            all_peers="node-$i:8080"
        else
            all_peers="$all_peers,node-$i:8080"
        fi
    done

    # Generate each node
    for ((i=1; i<=nodes; i++)); do
        # Build peer list excluding self
        local peers=""
        for ((j=1; j<=nodes; j++)); do
            if [ $i -ne $j ]; then
                if [ -z "$peers" ]; then
                    peers="node-$j:8080"
                else
                    peers="$peers,node-$j:8080"
                fi
            fi
        done
        
        local port=$((8080 + i))
        
        cat >> "$file" << EOF
  node-$i:
    build: .
    container_name: gossip-node-$i
    environment:
      - NODE_ID=node-$i
      - PORT=8080
      - PEERS=$peers
      - GOSSIP_INTERVAL_MIN=1s
      - GOSSIP_INTERVAL_MAX=3s
      - FANOUT=$fanout
    ports:
      - "$port:8080"
    networks:
      - gossip-network

EOF
    done

    cat >> "$file" << 'FOOTER'
networks:
  gossip-network:
    driver: bridge
FOOTER
}

# Function to run a single benchmark
run_benchmark() {
    local nodes=$1
    local fanout=$2
    
    echo -e "${CYAN}Testing: ${nodes} nodes, fanout=${fanout}${NC}"
    
    # Generate compose file
    generate_compose $nodes $fanout
    
    # Stop any running containers
    docker-compose -f docker-compose-benchmark.yml down 2>/dev/null || true
    
    # Start cluster
    docker-compose -f docker-compose-benchmark.yml up --build -d 2>/dev/null
    
    # Wait for containers to start
    sleep 8
    
    # Run load test and capture output
    OUTPUT=$(./loadtest.sh $UPDATES $CONCURRENCY $DELAY $nodes 2>&1)
    
    # Extract metrics from output
    THROUGHPUT=$(echo "$OUTPUT" | grep "Throughput:" | grep -oE '[0-9]+\.[0-9]+' | head -1)
    SEND_TIME=$(echo "$OUTPUT" | grep "Send Duration:" | grep -oE '[0-9]+\.[0-9]+' | head -1)
    PROP_TIME=$(echo "$OUTPUT" | grep "Propagation Time:" | grep -oE '[0-9]+\.[0-9]+' | head -1)
    TOTAL_TIME=$(echo "$OUTPUT" | grep "Total Time:" | grep -oE '[0-9]+\.[0-9]+' | head -1)
    P50=$(echo "$OUTPUT" | grep "P50:" | grep -oE '[0-9]+\.[0-9]+' | head -1)
    P99=$(echo "$OUTPUT" | grep "P99:" | grep -oE '[0-9]+\.[0-9]+' | head -1)
    CONVERGED=$(echo "$OUTPUT" | grep -c "FULL CONVERGENCE" || echo "0")
    
    if [ "$CONVERGED" -gt 0 ]; then
        CONVERGED="YES"
    else
        CONVERGED="NO"
    fi
    
    # Append to results
    echo "$nodes,$fanout,$THROUGHPUT,$SEND_TIME,$PROP_TIME,$TOTAL_TIME,$P50,$P99,$CONVERGED" >> "$RESULTS_FILE"
    
    echo -e "  Propagation: ${GREEN}${PROP_TIME}s${NC}, Throughput: ${GREEN}${THROUGHPUT} req/s${NC}, P99: ${MAGENTA}${P99}ms${NC}"
    
    # Stop cluster
    docker-compose -f docker-compose-benchmark.yml down 2>/dev/null || true
}

echo ""
echo -e "${BLUE}╔════════════════════════════════════════════════════════════════╗${NC}"
echo -e "${BLUE}║          GOSSIP PROTOCOL COMPREHENSIVE BENCHMARK               ║${NC}"
echo -e "${BLUE}╠════════════════════════════════════════════════════════════════╣${NC}"
echo -e "${BLUE}║${NC} Testing cluster sizes: 5, 7, 9 nodes"
echo -e "${BLUE}║${NC} Testing fanout values: 1, 2, 3, 4"
echo -e "${BLUE}║${NC} Updates per test: $UPDATES"
echo -e "${BLUE}╚════════════════════════════════════════════════════════════════╝${NC}"
echo ""

# Run benchmarks for all combinations
for nodes in 5 7 9; do
    echo ""
    echo -e "${YELLOW}═══════════════════════════════════════════════════════════════${NC}"
    echo -e "${YELLOW}  Testing ${nodes}-node cluster${NC}"
    echo -e "${YELLOW}═══════════════════════════════════════════════════════════════${NC}"
    
    for fanout in 1 2 3 4; do
        run_benchmark $nodes $fanout
        sleep 2
    done
done

echo ""
echo -e "${GREEN}═══════════════════════════════════════════════════════════════${NC}"
echo -e "${GREEN}  BENCHMARK COMPLETE!${NC}"
echo -e "${GREEN}═══════════════════════════════════════════════════════════════${NC}"
echo ""

# Display results table
echo -e "${BLUE}Results saved to: ${CYAN}$RESULTS_FILE${NC}"
echo ""
echo -e "${CYAN}Summary Table:${NC}"
echo ""
column -t -s',' "$RESULTS_FILE" 2>/dev/null || cat "$RESULTS_FILE"

# Cleanup
rm -f docker-compose-benchmark.yml
