package vpn

import (
	"context"
	"encoding/json"
	"time"
)

// JSON-in / JSON-out facade shared by the C exports and the CLI.

var Default = NewManager()

type regionInfo struct {
	ID      string `json:"id"`
	Name    string `json:"name"`
	Country string `json:"country"`
	Geo     bool   `json:"geo"`
}

func RegionsJSON() string {
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	rs, err := FetchRegions(ctx)
	if err != nil {
		return errJSON(err)
	}
	out := make([]regionInfo, 0, len(rs))
	for _, r := range rs {
		out = append(out, regionInfo{r.ID, r.Name, r.Country, r.Geo})
	}
	b, _ := json.Marshal(map[string]any{"regions": out})
	return string(b)
}

func ConnectJSON(cfgJSON string) string {
	var c Config
	if err := json.Unmarshal([]byte(cfgJSON), &c); err != nil {
		return errJSON(err)
	}
	return toJSON(Default.Connect(c))
}

func StatusJSON() string { return toJSON(Default.Status()) }

func Disconnect() { Default.Disconnect() }

func toJSON(s Status) string { b, _ := json.Marshal(s); return string(b) }

func errJSON(err error) string {
	b, _ := json.Marshal(map[string]string{"error": err.Error()})
	return string(b)
}
