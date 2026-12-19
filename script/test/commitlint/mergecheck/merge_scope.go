package main

import (
	"fmt"
	"os/exec"
	"regexp"
	"strings"
	"unicode"
)

var commitOID = regexp.MustCompile(`^[0-9a-f]{40}$`)

func graphGit(repo string, args ...string) (string, error) {
	c := exec.Command("git", append([]string{"-C", repo}, args...)...)
	b, e := c.Output()
	if e != nil {
		return "", fmt.Errorf("git graph verification failed: %w", e)
	}
	return strings.TrimSpace(string(b)), nil
}

func mergeTitle(repo, id string) (string, error) {
	c := exec.Command("git", "-C", repo, "show", "-s", "--format=%s", id)
	b, err := c.Output()
	if err != nil {
		return "", fmt.Errorf("git merge title verification failed: %w", err)
	}
	return strings.TrimRight(string(b), "\r\n"), nil
}

// These merges were already on main and cannot be rewritten. They are not graph
// roots: only their own titles are exempt for historical tag/dispatch scans.
const historicalAdoptionMerge = "fb7a85067449f316055fe4867318d2037e560455"

var historicalTitleExceptions = map[string]bool{
	historicalAdoptionMerge: true,
	// #412：倉庫改名前的佇列合併，標題 owner 為舊帳號。
	"0a8362d85337fd898fd2bda2299b37b5bd49d4b0": true,
	// #413：兩個父提交但標題非「合併：」或 GitHub 合併格式。
	"a33cd1513e523ca6e4890499ebe8751c07faa58e": true,
}

func titleException(kind, oid string) bool {
	return (kind == "tag" || kind == "dispatch_main") && historicalTitleExceptions[oid]
}

func validateMergeTitles(repo string, tips, excluded []string) error {
	return validateMergeTitlesForEvent(repo, tips, excluded, "")
}

func validateMergeTitlesForEvent(repo string, tips, excluded []string, kind string) error {
	return validateMergeTitlesSync(repo, tips, excluded, kind, syncContext{})
}

// syncContext 供核對 GitHub「更新分支」產生的同步主線合併提交；空值表示不接受。
// Ref 為 PR head 分支（僅 PR 階段）；Base 為 PR／佇列事件的 base，main push 則為 before；
// Main 為 tag 與 main 手動執行時已核對的 main（僅歷史掃描）。
type syncContext struct{ Ref, Base, Main string }

func validateMergeTitlesSync(repo string, tips, excluded []string, kind string, sync syncContext) error {
	if len(tips) == 0 || len(excluded) == 0 {
		return fmt.Errorf("missing graph boundary")
	}
	shallow, e := graphGit(repo, "rev-parse", "--is-shallow-repository")
	if e != nil || shallow != "false" {
		return fmt.Errorf("complete Git history required")
	}
	for _, id := range append(append([]string{}, tips...), excluded...) {
		if !commitOID.MatchString(id) {
			return fmt.Errorf("invalid commit identity")
		}
		if _, e = graphGit(repo, "cat-file", "-e", id+"^{commit}"); e != nil {
			return e
		}
	}
	args := []string{"rev-list", "--parents"}
	args = append(args, tips...)
	args = append(args, "--not")
	args = append(args, excluded...)
	listing, e := graphGit(repo, args...)
	if e != nil {
		return e
	}
	inRange := map[string]bool{}
	for _, line := range strings.Split(listing, "\n") {
		if f := strings.Fields(line); len(f) > 0 {
			inRange[f[0]] = true
		}
	}
	for _, line := range strings.Split(listing, "\n") {
		if line == "" {
			continue
		}
		fields := strings.Fields(line)
		if len(fields) > 3 {
			return fmt.Errorf("unsupported merge parent count")
		}
		if len(fields) == 3 {
			if titleException(kind, fields[0]) {
				continue
			}
			title, e := mergeTitle(repo, fields[0])
			if e != nil {
				return e
			}
			if strings.HasPrefix(title, "Merge pull request #") {
				if e := queueMergeCommitValid(repo, fields[0], title, fields[2]); e != nil {
					return e
				}
				continue
			}
			if kind == "pull_request" && sync.Ref != "" && title == "Merge branch 'main' into "+sync.Ref {
				if e := syncMergeValid(repo, fields[0], fields[1], fields[2], sync.Base, inRange); e != nil {
					return e
				}
				continue
			}
			if (kind == "merge_group" || kind == "push_main") && sync.Base != "" {
				if ref, ok := queueSyncBranch(title); ok {
					if e := queueSyncMergeValid(repo, listing, fields[0], fields[1], fields[2], ref, sync.Base, inRange); e != nil {
						return e
					}
					continue
				}
			}
			if (kind == "tag" || kind == "dispatch_main") && sync.Main != "" {
				if _, ok := queueSyncBranch(title); ok {
					if e := historySyncMergeValid(repo, fields[0], sync.Main, excluded); e != nil {
						return e
					}
					continue
				}
			}
			if !strings.HasPrefix(title, "合併：") || !strings.ContainsFunc(strings.TrimPrefix(title, "合併："), func(r rune) bool { return unicode.Is(unicode.Han, r) }) {
				return fmt.Errorf("new merge commit has invalid title: %s", fields[0])
			}
		}
	}
	return nil
}

type sourceEvent struct{ Kind, Checkout, RunSHA, Base, Head, Before, After, Main, HeadRef string }

func isAncestor(repo, ancestor, descendant string) bool {
	if !commitOID.MatchString(ancestor) || !commitOID.MatchString(descendant) {
		return false
	}
	return exec.Command("git", "-C", repo, "merge-base", "--is-ancestor", ancestor, descendant).Run() == nil
}

func deriveEventScope(repo string, event sourceEvent, anchor string) ([]string, []string, error) {
	if !commitOID.MatchString(event.Checkout) || event.Checkout != event.RunSHA || !commitOID.MatchString(anchor) {
		return nil, nil, fmt.Errorf("invalid checkout identity")
	}
	if _, err := graphGit(repo, "cat-file", "-e", event.Checkout+"^{commit}"); err != nil {
		return nil, nil, err
	}
	switch event.Kind {
	case "pull_request":
		if !isAncestor(repo, anchor, event.Base) || !commitOID.MatchString(event.Head) {
			return nil, nil, fmt.Errorf("invalid PR ancestry")
		}
		parents, err := graphGit(repo, "show", "-s", "--format=%P", event.Checkout)
		if err != nil || parents != event.Base+" "+event.Head {
			return nil, nil, fmt.Errorf("PR checkout parents mismatch")
		}
		tree, err := graphGit(repo, "rev-parse", event.Checkout+"^{tree}")
		if err != nil {
			return nil, nil, err
		}
		expected, err := graphGit(repo, "merge-tree", "--write-tree", event.Base, event.Head)
		if err != nil || tree != expected {
			return nil, nil, fmt.Errorf("PR checkout tree mismatch")
		}
		return []string{event.Head}, []string{event.Base}, nil
	case "merge_group":
		// 佇列分組：group head 必須由 base（main 當下）合成，範圍為 base 之後新增的提交，
		// 其中的合併提交須符合佇列合併標題規則（標題格式、中文 PR 標題、第二個父提交為 PR head）。
		if event.Head != event.Checkout || !commitOID.MatchString(event.Base) || !isAncestor(repo, anchor, event.Base) || !isAncestor(repo, event.Base, event.Head) {
			return nil, nil, fmt.Errorf("invalid merge group ancestry")
		}
		return []string{event.Head}, []string{event.Base}, nil
	case "push_main":
		if event.After != event.Checkout || !isAncestor(repo, anchor, event.Before) || !isAncestor(repo, event.Before, event.After) {
			return nil, nil, fmt.Errorf("invalid main push ancestry")
		}
		return []string{event.After}, []string{event.Before}, nil
	case "tag":
		if !isAncestor(repo, anchor, event.Checkout) || !isAncestor(repo, event.Checkout, event.Main) {
			return nil, nil, fmt.Errorf("tag is not an eligible main descendant")
		}
		return []string{event.Checkout}, []string{anchor}, nil
	case "dispatch_main":
		if event.Checkout != event.Main || !isAncestor(repo, anchor, event.Main) {
			return nil, nil, fmt.Errorf("invalid manual main identity")
		}
		return []string{event.Main}, []string{anchor}, nil
	default:
		return nil, nil, fmt.Errorf("unsupported event")
	}
}
