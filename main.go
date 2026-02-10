package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"log"
	"math/rand"
	"net/http"
	"os"
	"strings"
	"sync"
	"time"
)

// NodeState represents the state of a node that gets gossiped
type NodeState struct {
	NodeID    string    `json:"node_id"`
	Data      string    `json:"data"`
	Version   int       `json:"version"`
	UpdatedAt time.Time `json:"updated_at"`
}

// GossipMessage is the message exchanged between nodes
type GossipMessage struct {
	SenderID string               `json:"sender_id"`
	States   map[string]NodeState `json:"states"`
}

// Node represents a gossip protocol node
type Node struct {
	ID       string
	Port     string
	Peers    []string
	Fanout   int // Number of peers to gossip to each round
	mu       sync.RWMutex
	states   map[string]NodeState // Known states of all nodes
	gossipCh chan struct{}
}

// NewNode creates a new gossip node
func NewNode(id, port string, peers []string, fanout int) *Node {
	n := &Node{
		ID:       id,
		Port:     port,
		Peers:    peers,
		Fanout:   fanout,
		states:   make(map[string]NodeState),
		gossipCh: make(chan struct{}, 1),
	}

	// Initialize own state
	n.states[id] = NodeState{
		NodeID:    id,
		Data:      fmt.Sprintf("Hello from %s", id),
		Version:   1,
		UpdatedAt: time.Now(),
	}

	return n
}

// UpdateState updates this node's state (simulates local changes)
func (n *Node) UpdateState(data string) {
	n.mu.Lock()
	defer n.mu.Unlock()

	current := n.states[n.ID]
	current.Data = data
	current.Version++
	current.UpdatedAt = time.Now()
	n.states[n.ID] = current

	log.Printf("🔄 [%s] Updated local state to version %d: %s", n.ID, current.Version, data)
}

// MergeStates merges received states with local states
func (n *Node) MergeStates(received map[string]NodeState) int {
	n.mu.Lock()
	defer n.mu.Unlock()

	updatesApplied := 0

	for nodeID, receivedState := range received {
		localState, exists := n.states[nodeID]

		// Accept if we don't have this state or if received version is newer
		if !exists || receivedState.Version > localState.Version {
			n.states[nodeID] = receivedState
			updatesApplied++
			log.Printf("📥 [%s] Learned about %s (v%d): %s",
				n.ID, nodeID, receivedState.Version, receivedState.Data)
		}
	}

	return updatesApplied
}

// GetStates returns a copy of all known states
func (n *Node) GetStates() map[string]NodeState {
	n.mu.RLock()
	defer n.mu.RUnlock()

	copy := make(map[string]NodeState)
	for k, v := range n.states {
		copy[k] = v
	}
	return copy
}

// SelectRandomPeers selects random peers for gossiping (fanout)
func (n *Node) SelectRandomPeers(count int) []string {
	if len(n.Peers) <= count {
		return n.Peers
	}

	// Shuffle and pick first 'count' peers
	shuffled := make([]string, len(n.Peers))
	copy(shuffled, n.Peers)
	rand.Shuffle(len(shuffled), func(i, j int) {
		shuffled[i], shuffled[j] = shuffled[j], shuffled[i]
	})

	return shuffled[:count]
}

// Gossip sends state to random peers
func (n *Node) Gossip() {
	// Select random peers based on fanout setting
	peers := n.SelectRandomPeers(n.Fanout)
	if len(peers) == 0 {
		return
	}

	states := n.GetStates()
	msg := GossipMessage{
		SenderID: n.ID,
		States:   states,
	}

	for _, peer := range peers {
		go func(peerAddr string) {
			err := n.sendGossip(peerAddr, msg)
			if err != nil {
				log.Printf("⚠️  [%s] Failed to gossip to %s: %v", n.ID, peerAddr, err)
			} else {
				log.Printf("📤 [%s] Gossiped to %s (sent %d states)", n.ID, peerAddr, len(states))
			}
		}(peer)
	}
}

func (n *Node) sendGossip(peer string, msg GossipMessage) error {
	data, err := json.Marshal(msg)
	if err != nil {
		return err
	}

	url := fmt.Sprintf("http://%s/gossip", peer)
	resp, err := http.Post(url, "application/json", bytes.NewBuffer(data))
	if err != nil {
		return err
	}
	defer resp.Body.Close()

	return nil
}

// randomDuration returns a random duration between min and max
func randomDuration(min, max time.Duration) time.Duration {
	delta := max - min
	if delta <= 0 {
		return min
	}
	return min + time.Duration(rand.Int63n(int64(delta)))
}

// StartGossipLoop starts the periodic gossip with randomized intervals
func (n *Node) StartGossipLoop(minInterval, maxInterval time.Duration) {
	go func() {
		for {
			// Random interval between min and max to avoid thundering herd
			interval := randomDuration(minInterval, maxInterval)
			timer := time.NewTimer(interval)

			select {
			case <-timer.C:
				n.Gossip()
			case <-n.gossipCh:
				timer.Stop()
				n.Gossip()
			}
		}
	}()
}

// HTTP Handlers

func (n *Node) handleGossip(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "Method not allowed", http.StatusMethodNotAllowed)
		return
	}

	var msg GossipMessage
	if err := json.NewDecoder(r.Body).Decode(&msg); err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}

	updates := n.MergeStates(msg.States)
	log.Printf("📬 [%s] Received gossip from %s, applied %d updates", n.ID, msg.SenderID, updates)

	w.WriteHeader(http.StatusOK)
}

func (n *Node) handleState(w http.ResponseWriter, r *http.Request) {
	states := n.GetStates()
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(states)
}

func (n *Node) handleUpdate(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "Method not allowed", http.StatusMethodNotAllowed)
		return
	}

	var req struct {
		Data string `json:"data"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}

	n.UpdateState(req.Data)

	// Trigger immediate gossip after update
	select {
	case n.gossipCh <- struct{}{}:
	default:
	}

	w.WriteHeader(http.StatusOK)
	json.NewEncoder(w).Encode(map[string]string{"status": "updated"})
}

func (n *Node) handleHealth(w http.ResponseWriter, r *http.Request) {
	w.WriteHeader(http.StatusOK)
	json.NewEncoder(w).Encode(map[string]string{
		"status":  "healthy",
		"node_id": n.ID,
	})
}

func (n *Node) handleInfo(w http.ResponseWriter, r *http.Request) {
	states := n.GetStates()
	info := map[string]interface{}{
		"node_id":     n.ID,
		"peers":       n.Peers,
		"known_nodes": len(states),
		"states":      states,
	}
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(info)
}

func main() {
	// Get configuration from environment
	nodeID := os.Getenv("NODE_ID")
	if nodeID == "" {
		nodeID = "node-1"
	}

	port := os.Getenv("PORT")
	if port == "" {
		port = "8080"
	}

	peersStr := os.Getenv("PEERS")
	var peers []string
	if peersStr != "" {
		peers = strings.Split(peersStr, ",")
	}

	// Gossip interval range (randomized between min and max)
	minGossipInterval := 1 * time.Second
	maxGossipInterval := 3 * time.Second

	if intervalStr := os.Getenv("GOSSIP_INTERVAL_MIN"); intervalStr != "" {
		if d, err := time.ParseDuration(intervalStr); err == nil {
			minGossipInterval = d
		}
	}
	if intervalStr := os.Getenv("GOSSIP_INTERVAL_MAX"); intervalStr != "" {
		if d, err := time.ParseDuration(intervalStr); err == nil {
			maxGossipInterval = d
		}
	}
	// Legacy support: GOSSIP_INTERVAL sets both min and max
	if intervalStr := os.Getenv("GOSSIP_INTERVAL"); intervalStr != "" {
		if d, err := time.ParseDuration(intervalStr); err == nil {
			minGossipInterval = d
			maxGossipInterval = d
		}
	}

	fanout := 3 // default fanout
	if fanoutStr := os.Getenv("FANOUT"); fanoutStr != "" {
		if f, err := fmt.Sscanf(fanoutStr, "%d", &fanout); err != nil || f != 1 {
			fanout = 3
		}
	}

	// Create node
	node := NewNode(nodeID, port, peers, fanout)

	log.Printf("🚀 Starting Gossip Node: %s", nodeID)
	log.Printf("📡 Port: %s", port)
	log.Printf("👥 Peers: %v", peers)
	log.Printf("🔀 Fanout: %d", fanout)
	log.Printf("⏱️  Gossip Interval: %v - %v (randomized)", minGossipInterval, maxGossipInterval)

	// Start gossip loop with randomized interval
	node.StartGossipLoop(minGossipInterval, maxGossipInterval)

	// Setup HTTP handlers
	http.HandleFunc("/gossip", node.handleGossip)
	http.HandleFunc("/state", node.handleState)
	http.HandleFunc("/update", node.handleUpdate)
	http.HandleFunc("/health", node.handleHealth)
	http.HandleFunc("/info", node.handleInfo)
	http.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		html := fmt.Sprintf(`
<!DOCTYPE html>
<html>
<head>
    <title>Gossip Node: %s</title>
    <style>
        body { font-family: 'Courier New', monospace; background: #1a1a2e; color: #eee; padding: 20px; }
        h1 { color: #00d9ff; }
        .endpoint { background: #16213e; padding: 15px; margin: 10px 0; border-radius: 8px; border-left: 4px solid #00d9ff; }
        code { background: #0f3460; padding: 2px 8px; border-radius: 4px; }
        a { color: #00d9ff; }
    </style>
</head>
<body>
    <h1>🔮 Gossip Protocol Node: %s</h1>
    <div class="endpoint">
        <h3>GET <a href="/info">/info</a></h3>
        <p>Get node information and all known states</p>
    </div>
    <div class="endpoint">
        <h3>GET <a href="/state">/state</a></h3>
        <p>Get all known node states</p>
    </div>
    <div class="endpoint">
        <h3>GET <a href="/health">/health</a></h3>
        <p>Health check endpoint</p>
    </div>
    <div class="endpoint">
        <h3>POST /update</h3>
        <p>Update this node's data: <code>{"data": "new message"}</code></p>
    </div>
    <div class="endpoint">
        <h3>POST /gossip</h3>
        <p>Receive gossip from other nodes (internal)</p>
    </div>
</body>
</html>`, nodeID, nodeID)
		w.Header().Set("Content-Type", "text/html")
		w.Write([]byte(html))
	})

	// Start HTTP server
	addr := fmt.Sprintf(":%s", port)
	log.Printf("🌐 HTTP server starting on %s", addr)
	if err := http.ListenAndServe(addr, nil); err != nil {
		log.Fatalf("Failed to start server: %v", err)
	}
}
