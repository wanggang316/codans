package relay

import (
	"fmt"
	"testing"
)

// Measures reconnect-style token publication against a synthetic registry, not
// production traffic. A normal token list can be identical on every reconnect.
func BenchmarkSetUnchangedTokenHashes(b *testing.B) {
	for _, count := range []int{100, 1000, 10000} {
		b.Run(fmt.Sprintf("macs-%d", count), func(b *testing.B) {
			s, err := OpenStore(b.TempDir())
			if err != nil {
				b.Fatal(err)
			}
			hashes := []string{hashCredential("fixture-phone")}
			for i := 0; i < count; i++ {
				// Use a deterministic synthetic key for each record. This directly
				// seeds a store to isolate update latency from registration cost.
				id := fmt.Sprintf("%022d", i)
				s.macs[id] = &macRecord{
					SecretHash:  hashCredential("fixture-mac-" + id),
					TokenHashes: append([]string(nil), hashes...),
					TokensSet:   true,
				}
			}
			if err := s.saveLocked(); err != nil {
				b.Fatal(err)
			}
			id := fmt.Sprintf("%022d", count-1)
			b.ReportAllocs()
			b.ResetTimer()
			for range b.N {
				if err := s.SetTokenHashes(id, hashes); err != nil {
					b.Fatal(err)
				}
			}
		})
	}
}
