package mcpserver_test

import (
	"context"
	"net/http"
	"strings"
	"testing"

	"github.com/modelcontextprotocol/go-sdk/mcp"
	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
)

// TestMCPBlockTailPolicyAndAutoFit drives the two block settings issue #162 left
// behind over real MCP: the tail policy (filler or skip, with the retired cut
// refused) and auto_fit (off by default, settable, kept when omitted).
func TestMCPBlockTailPolicyAndAutoFit(t *testing.T) {
	ts := newHarness(t)
	token := bootstrapSession(t, ts)
	ctx := context.Background()
	client := mcp.NewClient(&mcp.Implementation{Name: "test-client", Version: "1.0.0"}, nil)
	session, err := client.Connect(ctx, &mcp.StreamableClientTransport{
		Endpoint:   ts.URL + "/mcp",
		HTTPClient: &http.Client{Transport: &bearerTransport{token: token}},
	}, nil)
	if err != nil {
		t.Fatalf("Connect: %v", err)
	}
	defer session.Close()

	block := callTool[domain.Block](t, ctx, session, "create_block", map[string]any{"name": "Late night"})
	if block.TailPolicy != domain.TailPolicyFiller {
		t.Fatalf("a new block came back with tail_policy %q, want filler", block.TailPolicy)
	}
	if block.AutoFit {
		t.Fatalf("a new block came back with auto_fit on")
	}

	// The retired policy is refused, with the reason.
	msg := callToolExpectError(t, ctx, session, "update_block", map[string]any{
		"block_id": block.ID, "name": "Late night", "tail_policy": "cut",
	})
	if !strings.Contains(msg, "retired") {
		t.Fatalf("got %q, want an error naming the retirement", msg)
	}

	upd := callTool[domain.Block](t, ctx, session, "update_block", map[string]any{
		"block_id": block.ID, "name": "Late night", "tail_policy": "skip", "auto_fit": true,
	})
	if upd.TailPolicy != domain.TailPolicySkip || !upd.AutoFit {
		t.Fatalf("update_block = %q/auto_fit=%v, want skip with auto_fit on", upd.TailPolicy, upd.AutoFit)
	}

	// Omitting both keeps what is stored, as the other block settings do.
	kept := callTool[domain.Block](t, ctx, session, "update_block", map[string]any{
		"block_id": block.ID, "name": "Late night HD",
	})
	if kept.TailPolicy != domain.TailPolicySkip || !kept.AutoFit {
		t.Fatalf("the update lost the settings: %q/auto_fit=%v", kept.TailPolicy, kept.AutoFit)
	}
}
