package tsuxray

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestXrayPingFreedom(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}))
	defer server.Close()
	one := func(proto string) map[string]any {
		return map[string]any{
			"xrayJson":    `{"outbounds":[{"tag":"proxy","protocol":"` + proto + `"}]}`,
			"outboundTag": "proxy",
		}
	}
	request, _ := json.Marshal(map[string]any{
		"configs": []map[string]any{one("freedom"), one("blackhole")},
		"timeout": 3, "url": server.URL,
	})
	out := XrayPing(string(request))
	t.Logf("%s", out)
	if !strings.Contains(out, `"success":true`) || !strings.Contains(out, `"success":false`) {
		t.Fatalf("want one ok and one failed: %s", out)
	}
}
