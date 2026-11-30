package main

import (
	"fmt"
	"os"
	"os/exec"
	"strings"
	"testing"
)

// checkMainlineEvent 以指定事件核對 base 之後、以 head 為頂端的主線範圍，讓同一張案例表
// 對佇列、main push 與歷史掃描（tag、main 手動執行，main 即 head）得到相同結論。呼叫端須已切換至 head。
// frozen 為固定清單中的其他 head，與 anchor 一樣排除在檢查範圍外。
func checkMainlineEvent(repo, kind, base, head, anchor string, frozen ...string) error {
	roots := append([]string{anchor}, frozen...)
	switch kind {
	case "merge_group":
		ref := "refs/heads/gh-readonly-queue/main/pr-7-" + head
		raw := fmt.Sprintf(`{"repository":{"full_name":"%s"},"merge_group":{"base_ref":"refs/heads/main","base_sha":"%s","head_ref":"%s","head_sha":"%s"}}`, fixedRepository, base, ref, head)
		return checkEventInRepository(repo, "merge_group", ref, head, "", []byte(raw), anchor, roots)
	case "push_main":
		raw := fmt.Sprintf(`{"repository":{"full_name":"%s"},"ref":"refs/heads/main","before":"%s","after":"%s"}`, fixedRepository, base, head)
		return checkEventInRepository(repo, "push", "refs/heads/main", head, "", []byte(raw), anchor, roots)
	case "tag", "dispatch_main":
		return checkHistoryEvent(repo, kind, head, head, anchor, frozen...)
	default:
		return fmt.Errorf("unsupported fixture event: %s", kind)
	}
}

var mainlineEvents = []string{"merge_group", "push_main", "tag", "dispatch_main"}

// TestMergeGroupSyncMainMerge 驗證合併佇列、main push 與歷史掃描範圍內的 `Merge branch 'main' into <分支>`：
// 分支名稱須由佇列合併提交（其 PR head 已由 API 核對為本倉庫）背書，並套用與 PR 階段相同的結構核對。
func TestMergeGroupSyncMainMerge(t *testing.T) {
	repo := t.TempDir()
	git := func(args ...string) string {
		t.Helper()
		c := exec.Command("git", args...)
		c.Dir = repo
		c.Env = append(os.Environ(), "GIT_AUTHOR_NAME=Fixture", "GIT_AUTHOR_EMAIL=fixture@example.invalid", "GIT_COMMITTER_NAME=Fixture", "GIT_COMMITTER_EMAIL=fixture@example.invalid")
		b, e := c.CombinedOutput()
		if e != nil {
			t.Fatalf("git %v: %s: %v", args, b, e)
		}
		return strings.TrimSpace(string(b))
	}
	write := func(name, content string) {
		t.Helper()
		if e := os.WriteFile(repo+"/"+name, []byte(content), 0o644); e != nil {
			t.Fatal(e)
		}
		git("add", name)
	}
	git("init", "--quiet", "-b", "main", repo)
	write("a.txt", "a\n")
	git("commit", "--quiet", "-m", "起點")
	root := git("rev-parse", "HEAD")
	git("switch", "--quiet", "-c", "feature/x")
	write("b.txt", "b\n")
	git("commit", "--quiet", "-m", "功能：新增 b")
	prOld := git("rev-parse", "HEAD")
	git("switch", "--quiet", "main")
	write("c.txt", "c\n")
	git("commit", "--quiet", "-m", "主線：新增 c")
	main1 := git("rev-parse", "HEAD")
	write("d.txt", "d\n")
	git("commit", "--quiet", "-m", "主線：新增 d")
	base := git("rev-parse", "HEAD")
	git("switch", "--quiet", "--detach", main1)
	write("e.txt", "e\n")
	git("commit", "--quiet", "-m", "主線：base 之後的提交")
	future := git("rev-parse", "HEAD")

	treeOf := func(a, b string) string { return git("merge-tree", "--write-tree", a, b) }
	merge := func(tree string, parents []string, msg ...string) string {
		args := []string{"commit-tree", tree}
		for _, p := range parents {
			args = append(args, "-p", p)
		}
		for _, m := range msg {
			args = append(args, "-m", m)
		}
		return git(args...)
	}
	syncTitle := "Merge branch 'main' into feature/x"
	good := merge(treeOf(prOld, main1), []string{prOld, main1}, syncTitle)
	git("switch", "--quiet", "--detach", good)
	write("extra.txt", "extra\n")
	extraTree := git("write-tree")
	git("reset", "--quiet", "--hard")
	git("clean", "--quiet", "-fd")
	// PR 分支與主線各自新增內容不同的 c.txt：兩父提交無法無衝突合併，人工解決後的 tree 不被接受。
	git("switch", "--quiet", "--detach", prOld)
	write("c.txt", "pr c\n")
	git("commit", "--quiet", "-m", "功能：另寫 c")
	prConflict := git("rev-parse", "HEAD")
	conflicted := merge(git("rev-parse", prConflict+"^{tree}"), []string{prConflict, main1}, syncTitle)

	owner := strings.SplitN(fixedRepository, "/", 2)[0]
	oldLookup := prHeadLookup
	defer func() { prHeadLookup = oldLookup }()

	// head 為 PR 分支最後一筆提交（同步合併或其後代）；queueRef 為佇列提交標題中的分支。
	runCase := func(kind, syncCommit, queueRef, headRepo string, queueMerge bool, frozen ...string) error {
		prHeadLookup = func(number int) (prHead_, error) {
			if number != 7 {
				return prHead_{}, fmt.Errorf("unknown PR")
			}
			return prHead_{SHA: syncCommit, Ref: queueRef, Repo: headRepo}, nil
		}
		var head string
		if queueMerge {
			head = merge(treeOf(base, syncCommit), []string{base, syncCommit}, fmt.Sprintf("Merge pull request #7 from %s/%s", owner, queueRef), "功能：新增 b")
		} else {
			head = merge(treeOf(base, syncCommit), []string{base, syncCommit}, "合併：手動合併")
		}
		git("switch", "--quiet", "--detach", head)
		return checkMainlineEvent(repo, kind, base, head, root, frozen...)
	}
	for _, tc := range []struct {
		name       string
		sync       string
		queueRef   string
		headRepo   string
		queueMerge bool
		want       bool
	}{
		{"sync merge accepted in queue", good, "feature/x", fixedRepository, true, true},
		{"PR head repository is a fork", good, "feature/x", "other-owner/windows_setup", true, false},
		{"title branch differs from queue PR branch", good, "feature/y", fixedRepository, true, false},
		{"no queue merge commit names the branch", good, "feature/x", fixedRepository, false, false},
		{"first parent is not a PR commit", merge(treeOf(main1, prOld), []string{main1, prOld}, syncTitle), "feature/x", fixedRepository, true, false},
		{"second parent is newer than base", merge(treeOf(prOld, future), []string{prOld, future}, syncTitle), "feature/x", fixedRepository, true, false},
		{"first parent is outside the range", merge(treeOf(main1, root), []string{main1, root}, syncTitle), "feature/x", fixedRepository, true, false},
		{"merge brings extra content", merge(extraTree, []string{prOld, main1}, syncTitle), "feature/x", fixedRepository, true, false},
		{"parents conflict and resolution is manual", conflicted, "feature/x", fixedRepository, true, false},
		{"other English title", merge(treeOf(prOld, main1), []string{prOld, main1}, "Merge branch 'dev' into feature/x"), "feature/x", fixedRepository, true, false},
	} {
		for _, kind := range mainlineEvents {
			t.Run(kind+"/"+tc.name, func(t *testing.T) {
				err := runCase(kind, tc.sync, tc.queueRef, tc.headRepo, tc.queueMerge)
				if (err == nil) != tc.want {
					t.Fatalf("want accepted=%v: %v", tc.want, err)
				}
			})
		}
	}
	// 固定清單的 head 一律排除在範圍外，卻不一定在主線；只看「不在範圍內」會把它誤當主線提交。
	frozenSecond := merge(treeOf(prOld, future), []string{prOld, future}, syncTitle)
	for _, kind := range mainlineEvents {
		t.Run(kind+"/second parent is a frozen head outside main", func(t *testing.T) {
			err := runCase(kind, frozenSecond, "feature/x", fixedRepository, true, future)
			if err == nil || !strings.Contains(err.Error(), "sync merge commit parents") {
				t.Fatalf("want rejected parents: %v", err)
			}
		})
	}
	// 未經佇列、直接以同步合併快轉 main：結構本身合法，但沒有佇列合併提交背書。
	direct := merge(treeOf(prOld, base), []string{prOld, base}, syncTitle)
	for _, kind := range mainlineEvents {
		t.Run(kind+"/sync merge pushed directly to main", func(t *testing.T) {
			git("switch", "--quiet", "--detach", direct)
			err := checkMainlineEvent(repo, kind, base, direct, root)
			if err == nil || !strings.Contains(err.Error(), "not backed by a queue pull request merge") {
				t.Fatalf("want missing queue backing: %v", err)
			}
		})
	}
}

// TestMergeGroupTwoQueuedPRs 驗證一組佇列含兩個 PR 時，同步合併的背書綁定到「自己的」PR：
// 夾帶在 A 的歷史、標題卻指向 B 分支的同步合併必須拒絕；B 自己歷史中的同一種同步合併可通過。
func TestMergeGroupTwoQueuedPRs(t *testing.T) {
	repo := t.TempDir()
	git := func(args ...string) string {
		t.Helper()
		c := exec.Command("git", args...)
		c.Dir = repo
		c.Env = append(os.Environ(), "GIT_AUTHOR_NAME=Fixture", "GIT_AUTHOR_EMAIL=fixture@example.invalid", "GIT_COMMITTER_NAME=Fixture", "GIT_COMMITTER_EMAIL=fixture@example.invalid")
		b, e := c.CombinedOutput()
		if e != nil {
			t.Fatalf("git %v: %s: %v", args, b, e)
		}
		return strings.TrimSpace(string(b))
	}
	write := func(name string) {
		t.Helper()
		if e := os.WriteFile(repo+"/"+name, []byte(name+"\n"), 0o644); e != nil {
			t.Fatal(e)
		}
		git("add", name)
	}
	git("init", "--quiet", "-b", "main", repo)
	write("a.txt")
	git("commit", "--quiet", "-m", "起點")
	root := git("rev-parse", "HEAD")
	branchCommit := func(name string) string {
		git("switch", "--quiet", "--detach", root)
		write("pr_" + name + ".txt")
		git("commit", "--quiet", "-m", "功能：新增 "+name)
		return git("rev-parse", "HEAD")
	}
	prA, prB := branchCommit("a"), branchCommit("b")
	git("switch", "--quiet", "--detach", root)
	write("c.txt")
	git("commit", "--quiet", "-m", "主線：新增 c")
	main1 := git("rev-parse", "HEAD")
	write("d.txt")
	git("commit", "--quiet", "-m", "主線：新增 d")
	base := git("rev-parse", "HEAD")
	treeOf := func(a, b string) string { return git("merge-tree", "--write-tree", a, b) }
	commit := func(parents []string, msg ...string) string {
		args := []string{"commit-tree", treeOf(parents[0], parents[1])}
		for _, p := range parents {
			args = append(args, "-p", p)
		}
		for _, m := range msg {
			args = append(args, "-m", m)
		}
		return git(args...)
	}
	owner := strings.SplitN(fixedRepository, "/", 2)[0]
	syncInto := func(branch string) string { return "Merge branch 'main' into " + branch }
	oldLookup := prHeadLookup
	defer func() { prHeadLookup = oldLookup }()
	run := func(kind, headA, headB string) error {
		heads := map[int]prHead_{7: {SHA: headA, Ref: "feature/a", Repo: fixedRepository}, 8: {SHA: headB, Ref: "feature/b", Repo: fixedRepository}}
		prHeadLookup = func(number int) (prHead_, error) {
			h, ok := heads[number]
			if !ok {
				return prHead_{}, fmt.Errorf("unknown PR")
			}
			return h, nil
		}
		queueA := commit([]string{base, headA}, fmt.Sprintf("Merge pull request #7 from %s/feature/a", owner), "功能：新增 a")
		queueB := commit([]string{queueA, headB}, fmt.Sprintf("Merge pull request #8 from %s/feature/b", owner), "功能：新增 b")
		git("switch", "--quiet", "--detach", queueB)
		return checkMainlineEvent(repo, kind, base, queueB, root)
	}
	for _, tc := range []struct {
		name         string
		headA, headB string
		want         bool
	}{
		{"each PR syncs its own branch", commit([]string{prA, main1}, syncInto("feature/a")), commit([]string{prB, main1}, syncInto("feature/b")), true},
		{"sync merge titled for B inside B history", prA, commit([]string{prB, main1}, syncInto("feature/b")), true},
		{"sync merge titled for B smuggled into A history", commit([]string{prA, main1}, syncInto("feature/b")), prB, false},
		{"sync merge titled for A smuggled into B history", prA, commit([]string{prB, main1}, syncInto("feature/a")), false},
	} {
		for _, kind := range mainlineEvents {
			t.Run(kind+"/"+tc.name, func(t *testing.T) {
				if err := run(kind, tc.headA, tc.headB); (err == nil) != tc.want {
					t.Fatalf("want accepted=%v: %v", tc.want, err)
				}
			})
		}
	}
}
