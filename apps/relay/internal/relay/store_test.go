package relay

import (
	"os"
	"path/filepath"
	"testing"
)

const storeTestMacID = "0123456789abcdef01234A"

func registeredStore(t *testing.T) *Store {
	t.Helper()
	s, err := OpenStore(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	ok, err := s.AuthenticateMac(storeTestMacID, "fixture-secret", true)
	if err != nil || !ok {
		t.Fatalf("register: ok=%v err=%v", ok, err)
	}
	return s
}

func reopenStore(t *testing.T, s *Store) *Store {
	t.Helper()
	reopened, err := OpenStore(filepath.Dir(s.path))
	if err != nil {
		t.Fatal(err)
	}
	if !reopened.Registered(storeTestMacID) {
		t.Fatal("registration missing after reopening store")
	}
	return reopened
}

func storeFileInfo(t *testing.T, s *Store) os.FileInfo {
	t.Helper()
	info, err := os.Stat(s.path)
	if err != nil {
		t.Fatal(err)
	}
	return info
}

func TestSetTokenHashesUnchangedSkipsWrite(t *testing.T) {
	s := registeredStore(t)
	hashes := []string{hashCredential("old-token")}
	if err := s.SetTokenHashes(storeTestMacID, hashes); err != nil {
		t.Fatal(err)
	}
	before := storeFileInfo(t, s)
	if err := s.SetTokenHashes(storeTestMacID, hashes); err != nil {
		t.Fatal(err)
	}
	if !os.SameFile(before, storeFileInfo(t, s)) {
		t.Fatal("unchanged publication replaced the store file")
	}
	if err := s.SetTokenHashes(storeTestMacID, []string{hashCredential("new-token")}); err != nil {
		t.Fatal(err)
	}
	if os.SameFile(before, storeFileInfo(t, s)) {
		t.Fatal("changed publication did not replace the store file")
	}
	for _, store := range []*Store{s, reopenStore(t, s)} {
		if store.TokenAllowed(storeTestMacID, "old-token") || !store.TokenAllowed(storeTestMacID, "new-token") {
			t.Fatal("token replacement not applied")
		}
	}
}

func TestSetTokenHashesInitialEmptyPersists(t *testing.T) {
	s := registeredStore(t)
	if !s.TokensPending(storeTestMacID) {
		t.Fatal("expected initial tokens pending")
	}
	if err := s.SetTokenHashes(storeTestMacID, nil); err != nil {
		t.Fatal(err)
	}
	if s.TokensPending(storeTestMacID) || reopenStore(t, s).TokensPending(storeTestMacID) {
		t.Fatal("empty initial publication must clear pending in memory and on disk")
	}
	before := storeFileInfo(t, s)
	if err := s.SetTokenHashes(storeTestMacID, []string{}); err != nil {
		t.Fatal(err)
	}
	if !os.SameFile(before, storeFileInfo(t, s)) {
		t.Fatal("unchanged empty publication replaced the store file")
	}
}

func TestSetTokenHashesRetriesFailedPersistence(t *testing.T) {
	s := registeredStore(t)
	if err := s.SetTokenHashes(storeTestMacID, []string{hashCredential("old-token")}); err != nil {
		t.Fatal(err)
	}
	path := s.path
	s.path = filepath.Join(filepath.Dir(path), "missing", storeFileName)
	hashes := []string{hashCredential("new-token")}
	for range 2 {
		if err := s.SetTokenHashes(storeTestMacID, hashes); err == nil {
			t.Fatal("failed persistence must be retried even for identical hashes")
		}
		if s.TokenAllowed(storeTestMacID, "old-token") || !s.TokenAllowed(storeTestMacID, "new-token") {
			t.Fatal("revocation must take effect in memory despite failed persistence")
		}
	}
	s.path = path
	if err := s.SetTokenHashes(storeTestMacID, hashes); err != nil {
		t.Fatal(err)
	}
	reopened := reopenStore(t, s)
	if reopened.TokenAllowed(storeTestMacID, "old-token") || !reopened.TokenAllowed(storeTestMacID, "new-token") {
		t.Fatal("retry did not persist token replacement")
	}
	before := storeFileInfo(t, s)
	if err := s.SetTokenHashes(storeTestMacID, hashes); err != nil {
		t.Fatal(err)
	}
	if !os.SameFile(before, storeFileInfo(t, s)) {
		t.Fatal("successful retry did not restore unchanged fast path")
	}
}

func TestSetTokenHashesRetriesOtherFailedStoreWrite(t *testing.T) {
	s := registeredStore(t)
	hashes := []string{hashCredential("token")}
	if err := s.SetTokenHashes(storeTestMacID, hashes); err != nil {
		t.Fatal(err)
	}
	path := s.path
	s.path = filepath.Join(filepath.Dir(path), "missing", storeFileName)
	if err := s.SetLastSeen(storeTestMacID, "sleeping", 123); err == nil {
		t.Fatal("expected persistence failure")
	}
	s.path = path
	if err := s.SetTokenHashes(storeTestMacID, hashes); err != nil {
		t.Fatal(err)
	}
	if state, at := reopenStore(t, s).LastSeen(storeTestMacID); state != "sleeping" || at != 123 {
		t.Fatalf("retry lost pending store write: state=%q at=%d", state, at)
	}
}
