# Gossip Protocol Simulation with Docker

A demonstration of the **gossip protocol** (epidemic protocol) using Go and Docker.

## What is the Gossip Protocol?

The **Gossip Protocol** is a peer-to-peer communication mechanism inspired by how rumors spread in social networks. Each node periodically selects **random peers** and exchanges information. Over time, all nodes eventually learn about all updates.

```
      🗣️ "Did you hear?"
     /    \
   Node A  Node B
     \      /
      Node C ──► Node D ──► Node E
                  "Pass it on!"
```

### Key Properties

| Property | Description |
|----------|-------------|
| **Scalable** | O(log N) rounds to propagate to N nodes |
| **Fault-tolerant** | No single point of failure |
| **Eventually Consistent** | All nodes converge to the same state |
| **Decentralized** | No leader or coordinator required |

### Real-World Use Cases

- **Apache Cassandra** - Node discovery, failure detection, schema propagation
- **Amazon DynamoDB** - Membership protocol, failure detection
- **HashiCorp Consul/Serf** - Service discovery, cluster membership
- **Redis Cluster** - Node-to-node communication
- **Bitcoin/Ethereum** - Transaction and block propagation

## Quick Start

```bash
# Build and start 5-node cluster
docker-compose up --build

# Run in background
docker-compose up --build -d
```

### Access Nodes

| Node | URL |
|------|-----|
| Node 1 | http://localhost:8081 |
| Node 2 | http://localhost:8082 |
| Node 3 | http://localhost:8083 |
| Node 4 | http://localhost:8084 |
| Node 5 | http://localhost:8085 |

## API Endpoints

```bash
# Get node info and all known states
curl http://localhost:8081/info | jq

# Get all node states
curl http://localhost:8081/state | jq

# Health check
curl http://localhost:8081/health

# Update node data (triggers immediate gossip)
curl -X POST http://localhost:8081/update \
  -H "Content-Type: application/json" \
  -d '{"data": "Hello from node 1!"}'
```

## Demo: Watch Gossip Propagation

**Terminal 1** - Watch node state:
```bash
watch -n 1 'curl -s http://localhost:8081/state | jq'
```

**Terminal 2** - Send update to a different node:
```bash
curl -X POST http://localhost:8085/update \
  -H "Content-Type: application/json" \
  -d '{"data": "Secret message from node 5"}'
```

Watch the update propagate from Node 5 → random peers → all nodes!

## Configuration

| Variable | Default | Description |
|----------|---------|-------------|
| `NODE_ID` | node-1 | Unique node identifier |
| `PORT` | 8080 | HTTP server port |
| `PEERS` | (empty) | Comma-separated peer addresses |
| `GOSSIP_INTERVAL_MIN` | 1s | Minimum gossip interval |
| `GOSSIP_INTERVAL_MAX` | 3s | Maximum gossip interval |
| `FANOUT` | 3 | Number of peers to gossip to per round |

**Note**: Gossip interval is randomized between MIN and MAX to avoid the "thundering herd" problem where all nodes gossip simultaneously.

## Running Larger Clusters

```bash
# 7-node cluster
docker-compose -f docker-compose-7nodes.yml up --build -d

# 9-node cluster
docker-compose -f docker-compose-9nodes.yml up --build -d
```

## Load Testing

```bash
# Run load test (100 updates, 10 concurrent, 30ms delay, 5 nodes)
./loadtest.sh 100 10 30 5

# Heavy load test
./loadtest.sh 500 20 10 5
```

## View Logs

```bash
# All nodes
docker-compose logs -f

# Specific node
docker-compose logs -f node-1
```

### Log Symbols
- 🚀 Node startup
- 📤 Sending gossip to peer
- 📬 Received gossip from peer
- 📥 Learned new state from gossip
- 🔄 Local state updated

## Clean Up

```bash
docker-compose down
docker-compose down --rmi all  # Also remove images
```

## Benchmarks

For detailed performance benchmarks and fanout comparisons, see **[BENCHMARKS.md](BENCHMARKS.md)**.

Quick summary:
- **Recommended fanout**: 3
- **Eventual consistency time**: ~2.5 seconds
- **Throughput**: 70+ req/s
- **P50 latency**: ~3.5ms

## Project Structure

```
gossip-protocol/
├── main.go                    # Go implementation
├── go.mod                     # Go module
├── Dockerfile                 # Docker build
├── docker-compose.yml         # 5-node cluster
├── docker-compose-7nodes.yml  # 7-node cluster
├── docker-compose-9nodes.yml  # 9-node cluster
├── loadtest.sh               # Load testing script
├── benchmark.sh              # Full benchmark suite
├── BENCHMARKS.md             # Detailed benchmark results
└── README.md                 # This file
```
