package main

import (
	"fmt"
	"os"
	"os/exec"
	"strings"
	"testing"
)

func TestFrozenManifestRoots(t *testing.T) {
	roots, e := frozenRoots()
	if e != nil || len(roots) != 24 || roots[0] != fixedAnchor {
		t.Fatalf("invalid roots: %d %v", len(roots), e)
	}
	saved := frozenManifest
	defer func() { frozenManifest = saved }()
	frozenManifest = append(append([]byte{}, saved...), ' ')
	if _, e = frozenRoots(); e == nil {
		t.Fatal("modified manifest accepted")
	}
}
func TestEventMetadataFailsClosed(t *testing.T) {
	sha := strings.Repeat("a", 40)
	base := strings.Repeat("b", 40)
	before := strings.Repeat("c", 40)
	pr := fmt.Sprintf(`{"repository":{"full_name":"%s"},"number":3,"pull_request":{"number":3,"base":{"sha":"%s","ref":"main","repo":{"full_name":"%s"}},"head":{"sha":"%s"}}}`, fixedRepository, base, fixedRepository, sha)
	push := fmt.Sprintf(`{"repository":{"full_name":"%s"},"ref":"refs/heads/main","before":"%s","after":"%s"}`, fixedRepository, before, sha)
	for _, tc := range []struct {
		name, kind, ref, raw string
		ok                   bool
	}{
		{"pr", "pull_request", "refs/pull/3/merge", pr, true},
		{"wrong PR ref", "pull_request", "refs/pull/4/merge", pr, false},
		{"wrong repo", "pull_request", "refs/pull/3/merge", strings.Replace(pr, fixedRepository, "other/repo", 1), false},
		{"wrong number", "pull_request", "refs/pull/3/merge", strings.Replace(pr, `"number":3,"pull_request"`, `"number":4,"pull_request"`, 1), false},
		{"push", "push", "refs/heads/main", push, true},
		{"wrong ref", "push", "refs/heads/other", push, false},
		{"tag", "push", "refs/tags/v1.0.0", fmt.Sprintf(`{"repository":{"full_name":"%s"},"ref":"refs/tags/v1.0.0","after":"%s"}`, fixedRepository, sha), true},
		{"manual", "workflow_dispatch", "refs/heads/main", fmt.Sprintf(`{"repository":{"full_name":"%s"}}`, fixedRepository), true},
		{"manual branch", "workflow_dispatch", "refs/heads/other", fmt.Sprintf(`{"repository":{"full_name":"%s"}}`, fixedRepository), false},
		{"unknown queue", "merge_group", "refs/heads/main", push, false},
		{"missing event", "push", "refs/heads/main", `{}`, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			_, e := parseSourceEvent(tc.kind, tc.ref, sha, base, []byte(tc.raw))
			if (e == nil) != tc.ok {
				t.Fatalf("want %v: %v", tc.ok, e)
			}
		})
	}
}

// TestEventRepositoryUsesCurrentOrganization pins literal names so a constant
// edit cannot silently move both sides of the comparison together.
func TestEventRepositoryUsesCurrentOrganization(t *testing.T) {
	sha := strings.Repeat("a", 40)
	base := strings.Repeat("b", 40)
	event := func(repo string) []byte {
		return []byte(fmt.Sprintf(`{"repository":{"full_name":"%s"},"number":3,"pull_request":{"number":3,"base":{"sha":"%s","ref":"main","repo":{"full_name":"%s"}},"head":{"sha":"%s"}}}`, repo, base, repo, sha))
	}
	if _, e := parseSourceEvent("pull_request", "refs/pull/3/merge", sha, base, event("ycpss91255-lab/windows_setup")); e != nil {
		t.Fatalf("current organization event rejected: %v", e)
	}
	for _, old := range []string{"ycpss91255/windows_setup", "ycpss91255-docker/windows_setup"} {
		if _, e := parseSourceEvent("pull_request", "refs/pull/3/merge", sha, base, event(old)); e == nil {
			t.Fatalf("former repository name accepted: %s", old)
		}
	}
	if fixedRemote != "https://github.com/ycpss91255-lab/windows_setup.git" {
		t.Fatalf("fetch remote not on current organization: %s", fixedRemote)
	}
}

// TestCurrentMainDispatchAdoption uses a local-only temporary repository; no tag or network is created.
func TestCurrentMainDispatchAdoption(t *testing.T) {
	if os.Getenv("WINDOWS_SETUP_VERIFY_ADOPTION_GRAPH") != "1" {
		t.Skip("opt-in local full-history verification")
	}
	source, err := exec.Command("git", "rev-parse", "--show-toplevel").Output()
	if err != nil {
		t.Fatal(err)
	}
	sourceRoot := strings.TrimSpace(string(source))
	roots, err := frozenRoots()
	if err != nil {
		t.Fatal(err)
	}
	const main = "66b5b0fb7a49816f3735465a18f0ca8986219de4"
	repo := t.TempDir()
	git := func(args ...string) {
		t.Helper()
		c := exec.Command("git", args...)
		c.Dir = repo
		if out, e := c.CombinedOutput(); e != nil {
			t.Fatalf("git %v: %s: %v", args, out, e)
		}
	}
	git("init", "--quiet", repo)
	args := append([]string{"fetch", "--quiet", "--no-tags", sourceRoot, main}, roots...)
	git(args...)
	git("checkout", "--quiet", "--detach", main)
	raw := []byte(fmt.Sprintf(`{"repository":{"full_name":"%s"}}`, fixedRepository))
	if err := checkEventInRepository(repo, "workflow_dispatch", "refs/heads/main", main, main, raw, fixedAnchor, roots); err != nil {
		t.Fatalf("existing main dispatch rejected: %v", err)
	}
	push := []byte(fmt.Sprintf(`{"repository":{"full_name":"%s"},"ref":"refs/heads/main","before":"%s","after":"%s"}`, fixedRepository, fixedAnchor, main))
	if err := checkEventInRepository(repo, "push", "refs/heads/main", main, "", push, fixedAnchor, roots); err == nil {
		t.Fatal("new push incorrectly exempted historical merge")
	}

	// A new invalid descendant, and the same invalid merge as an ancestor of a
	// later valid merge, must both remain visible to historical scans.
	makeMerge := func(title string, first string) string {
		t.Helper()
		c := exec.Command("git", "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit-tree", main+"^{tree}", "-p", first, "-p", fixedAnchor, "-m", title)
		c.Dir = repo
		out, e := c.CombinedOutput()
		if e != nil {
			t.Fatalf("commit-tree: %s: %v", out, e)
		}
		return strings.TrimSpace(string(out))
	}
	bad := makeMerge("wrong new title", main)
	good := makeMerge("合併：後續有效", bad)
	for _, tip := range []string{bad, good} {
		for _, kind := range []string{"tag", "dispatch_main"} {
			if err := validateMergeTitlesForEvent(repo, []string{tip}, roots, kind); err == nil {
				t.Fatalf("invalid other merge accepted for %s", kind)
			}
		}
	}

}

func TestHistoricalAdoptionExceptionIsExactAndEventScoped(t *testing.T) {
	exempt := map[string]bool{
		"fb7a85067449f316055fe4867318d2037e560455": true,
		"0a8362d85337fd898fd2bda2299b37b5bd49d4b0": true, // #412
		"a33cd1513e523ca6e4890499ebe8751c07faa58e": true, // #413
	}
	for _, kind := range []string{"tag", "dispatch_main", "pull_request", "push_main", "merge_group", "unknown", ""} {
		for _, oid := range []string{
			"fb7a85067449f316055fe4867318d2037e560455",
			"0a8362d85337fd898fd2bda2299b37b5bd49d4b0",
			"a33cd1513e523ca6e4890499ebe8751c07faa58e",
			"0a8362d85337fd898fd2bda2299b37b5bd49d4b",
			"A33CD1513E523CA6E4890499EBE8751C07FAA58E",
			strings.Repeat("a", 40),
		} {
			want := exempt[oid] && (kind == "tag" || kind == "dispatch_main")
			if titleException(kind, oid) != want {
				t.Fatalf("unexpected exception kind=%s oid=%s", kind, oid)
			}
		}
	}
}

// TestCurrentMainReleaseScanReplay 以真實 main 歷史重放標籤與 main 手動執行的歷史掃描；
// 僅在本機暫存倉庫建立標籤，不連網、不推送。
func TestCurrentMainReleaseScanReplay(t *testing.T) {
	if os.Getenv("WINDOWS_SETUP_VERIFY_ADOPTION_GRAPH") != "1" {
		t.Skip("opt-in local full-history verification")
	}
	source, err := exec.Command("git", "rev-parse", "--show-toplevel").Output()
	if err != nil {
		t.Fatal(err)
	}
	sourceRoot := strings.TrimSpace(string(source))
	roots, err := frozenRoots()
	if err != nil {
		t.Fatal(err)
	}
	const main = "ae9cc5552b41fcfb5f205670774e3adab417222b"
	const ownerRename = "0a8362d85337fd898fd2bda2299b37b5bd49d4b0"   // #412
	const nonMergeTitle = "a33cd1513e523ca6e4890499ebe8751c07faa58e" // #413
	repo := t.TempDir()
	git := func(args ...string) string {
		t.Helper()
		c := exec.Command("git", args...)
		c.Dir = repo
		out, e := c.CombinedOutput()
		if e != nil {
			t.Fatalf("git %v: %s: %v", args, out, e)
		}
		return strings.TrimSpace(string(out))
	}
	git("init", "--quiet", repo)
	git(append([]string{"fetch", "--quiet", "--no-tags", sourceRoot, main}, roots...)...)
	git("checkout", "--quiet", "--detach", main)
	for _, oid := range []string{ownerRename, nonMergeTitle} {
		if git("rev-list", "--count", "--merges", oid+"^!") != "1" {
			t.Fatalf("%s is not a merge commit", oid)
		}
		if git("merge-base", "--is-ancestor", fixedAnchor, oid) != "" {
			t.Fatalf("unexpected merge-base output")
		}
	}

	// 逐筆以提交本身為範圍重放（排除其父提交）。完整範圍另含 #409 尚未決定的同步主線合併，
	// 歷史掃描仍拒絕它們，因此這裡同時確認同步合併 d86e7640 未被本豁免放行。
	single := func(oid string) []string {
		parents := strings.Fields(git("show", "-s", "--format=%P", oid))
		return append(parents, roots...)
	}
	for _, oid := range []string{ownerRename, nonMergeTitle} {
		for _, kind := range []string{"tag", "dispatch_main"} {
			if err := validateMergeTitlesForEvent(repo, []string{oid}, single(oid), kind); err != nil {
				t.Fatalf("%s rejected for %s: %v", oid, kind, err)
			}
		}
		// main push、PR 與佇列範圍不套用歷史豁免。
		for _, kind := range []string{"push_main", "pull_request", "merge_group", ""} {
			if err := validateMergeTitlesForEvent(repo, []string{oid}, single(oid), kind); err == nil {
				t.Fatalf("%s accepted for %q", oid, kind)
			}
		}
	}
	const syncMerge = "d86e7640fc936bafabf3447dcc2719d9dd01b877"
	for _, kind := range []string{"tag", "dispatch_main"} {
		if err := validateMergeTitlesForEvent(repo, []string{syncMerge}, single(syncMerge), kind); err == nil {
			t.Fatalf("sync merge accepted for %s", kind)
		}
	}
	dispatch := []byte(fmt.Sprintf(`{"repository":{"full_name":"%s"}}`, fixedRepository))
	if err := checkEventInRepository(repo, "workflow_dispatch", "refs/heads/main", main, main, dispatch, fixedAnchor, roots); err == nil {
		t.Fatal("full history dispatch unexpectedly accepted while #409 sync merges remain")
	}

	// 其他不合格合併（含複製豁免提交標題但 SHA 不同者）仍被拒，且不因位於有效合併之下而被略過。
	makeMerge := func(title, first string) string {
		t.Helper()
		c := exec.Command("git", "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit-tree", main+"^{tree}", "-p", first, "-p", fixedAnchor, "-m", title)
		c.Dir = repo
		out, e := c.CombinedOutput()
		if e != nil {
			t.Fatalf("commit-tree: %s: %v", out, e)
		}
		return strings.TrimSpace(string(out))
	}
	for _, oid := range []string{ownerRename, nonMergeTitle} {
		copied := makeMerge(git("show", "-s", "--format=%B", oid), main)
		later := makeMerge("合併：後續有效", copied)
		for _, tip := range []string{copied, later} {
			for _, kind := range []string{"tag", "dispatch_main"} {
				if err := validateMergeTitlesForEvent(repo, []string{tip}, roots, kind); err == nil {
					t.Fatalf("copied title of %s accepted for %s", oid, kind)
				}
			}
		}
	}
	bad := makeMerge("wrong new title", main)
	for _, kind := range []string{"tag", "dispatch_main"} {
		if err := validateMergeTitlesForEvent(repo, []string{bad}, roots, kind); err == nil {
			t.Fatalf("invalid other merge accepted for %s", kind)
		}
	}
}
