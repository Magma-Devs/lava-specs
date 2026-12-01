// writelock prints, for every spec in a lava-specs tree, the apis smart-router's write-method lock
// loads stateful although the spec leaves them non-stateful (smart-router PRD for per-chain error
// classification, §4.5 and §5.3; MAG-5846).
//
// It is not built in this repository. spec_errors.yml copies it into a smart-router checkout at a
// router release and builds it there, so the table (`specvalidate write-methods` exports the same
// one), an api's identity and the import expansion are that release's own, never a copy kept here.
// The workflow runs it over a PR's base and head and fails a write the lock forces only at head:
// the PR cleared or omitted `stateful` on an api the router's table lists.
//
//	writelock DIR
//
// prints {"<INDEX>": {"forced": {"<interface>": ["<api>", ...]}}, ...}, or {"error": "..."} for a
// spec that does not expand. DIR's top-level *.json files are the catalog, as the router's GitHub
// fetcher and specvalidate read it: what sits below is tooling, such as skill fixtures.
package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"

	spectypes "github.com/magma-Devs/smart-router/types/spec"
	"github.com/magma-Devs/smart-router/utils/keeper"
)

type result struct {
	Forced map[string][]string `json:"forced,omitempty"`
	Error  string              `json:"error,omitempty"`
}

func main() {
	if len(os.Args) != 2 {
		fmt.Fprintln(os.Stderr, "usage: writelock DIR")
		os.Exit(2)
	}
	raw, err := readCatalog(os.Args[1])
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}
	out := make(map[string]result, len(raw))
	for index := range raw {
		// Expansion writes the parents' collections into the specs it reads, so every spec expands
		// from a fresh decoding of its own import closure, never from a map another expansion used.
		catalog, err := closure(raw, index)
		if err != nil {
			out[index] = result{Error: err.Error()}
			continue
		}
		_, report, err := keeper.ExpandSpecWithWriteLock(catalog, index)
		if err != nil {
			out[index] = result{Error: err.Error()}
			continue
		}
		for _, names := range report.Forced {
			sort.Strings(names)
		}
		out[index] = result{Forced: report.Forced}
	}
	encoder := json.NewEncoder(os.Stdout)
	encoder.SetIndent("", "  ")
	if err := encoder.Encode(out); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}
}

// readCatalog is every spec in dir's top-level *.json files, undecoded, keyed by index; a later file
// wins for the same index, as the router's loaders do. A file that is not a proposal (the repository's
// compatibility.json) holds no specs.
func readCatalog(dir string) (map[string]json.RawMessage, error) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil, err
	}
	var files []string
	for _, entry := range entries {
		if !entry.IsDir() && strings.HasSuffix(entry.Name(), ".json") {
			files = append(files, filepath.Join(dir, entry.Name()))
		}
	}
	sort.Strings(files)
	raw := map[string]json.RawMessage{}
	for _, file := range files {
		contents, err := os.ReadFile(file)
		if err != nil {
			return nil, err
		}
		var proposal struct {
			Proposal struct {
				Specs []json.RawMessage `json:"specs"`
			} `json:"proposal"`
		}
		if err := json.Unmarshal(contents, &proposal); err != nil {
			return nil, fmt.Errorf("%s: %w", file, err)
		}
		for _, spec := range proposal.Proposal.Specs {
			var keys struct {
				Index string `json:"index"`
			}
			if err := json.Unmarshal(spec, &keys); err != nil {
				return nil, fmt.Errorf("%s: %w", file, err)
			}
			raw[keys.Index] = spec
		}
	}
	return raw, nil
}

// closure decodes index and every spec it imports, directly or not, afresh. An import the catalog
// lacks is left out: the expansion reports it.
func closure(raw map[string]json.RawMessage, index string) (map[string]spectypes.Spec, error) {
	catalog := map[string]spectypes.Spec{}
	var walk func(string) error
	walk = func(index string) error {
		if _, seen := catalog[index]; seen {
			return nil
		}
		data, found := raw[index]
		if !found {
			return nil
		}
		var spec spectypes.Spec
		if err := json.Unmarshal(data, &spec); err != nil {
			return fmt.Errorf("%s: %w", index, err)
		}
		catalog[index] = spec
		for _, imported := range spec.Imports {
			if err := walk(imported); err != nil {
				return err
			}
		}
		return nil
	}
	return catalog, walk(index)
}
