// writelock prints, for every spec in a lava-specs tree, the apis smart-router's write-method lock
// loads stateful although the spec leaves them non-stateful (smart-router PRD for per-chain error
// classification, §4.5 and §5.3; MAG-5846).
//
// It is not built in this repository. spec_errors.yml copies it into a smart-router checkout at a
// router release and builds it there, so the table (`specvalidate write-methods` exports the same
// one), an api's identity and the import expansion are that release's own, never a copy kept here.
// The workflow runs it over a PR's base and head and fails a write the lock forces only at head:
// the PR cleared or omitted `stateful` on an api the router's table lists. It also fails a listed
// write the base declares and the head no longer serves: a request for it is then relayed as a
// read, to one provider.
//
//	writelock DIR
//
// prints, per spec, four lists, each {"<interface>": ["<api>", ...]}:
//
//	forced                the listed writes the spec leaves non-stateful, which the router loads
//	                      stateful anyway
//	declared              the listed writes the spec declares enabled, whatever their `stateful`
//	present               the listed writes the spec declares at all in an enabled collection,
//	                      enabled or not: the router refuses a request for a disabled api
//	                      (smart-router #490), so a disabled one is not relayed as a read
//	disabled_collections  every api in a collection the spec disables. A router release without
//	                      smart-router #869 serves enabled collections only, so it relays a request
//	                      for one of them as an undeclared method: a read, to one provider
//
// or {"error": "..."} for a spec that does not expand. declared and present come from the same lock,
// run over a copy of the spec's closure with every api's `stateful` cleared (and, for present, every
// api enabled): the lock then names every listed write the spec has in an enabled collection. It
// skips a disabled collection, so disabled_collections comes from the expanded spec.
// DIR's top-level *.json files are the catalog, as the router's GitHub fetcher and specvalidate read
// it: what sits below is tooling, such as skill fixtures.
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
	Forced              map[string][]string `json:"forced,omitempty"`
	Declared            map[string][]string `json:"declared,omitempty"`
	Present             map[string][]string `json:"present,omitempty"`
	DisabledCollections map[string][]string `json:"disabled_collections,omitempty"`
	Error               string              `json:"error,omitempty"`
}

// lock expands index from a fresh decoding of its closure, with edit applied to every api first, and
// returns what the write-method lock forced and the expanded spec.
func lock(raw map[string]json.RawMessage, index string, edit func(*spectypes.Api)) (map[string][]string, *spectypes.Spec, error) {
	catalog, err := closure(raw, index)
	if err != nil {
		return nil, nil, err
	}
	if edit != nil {
		for _, spec := range catalog {
			for _, collection := range spec.ApiCollections {
				if collection == nil {
					continue
				}
				for _, api := range collection.Apis {
					if api != nil {
						edit(api)
					}
				}
			}
		}
	}
	spec, report, err := keeper.ExpandSpecWithWriteLock(catalog, index)
	if err != nil {
		return nil, nil, err
	}
	for _, names := range report.Forced {
		sort.Strings(names)
	}
	return report.Forced, spec, nil
}

// disabledCollections lists every api of the collections spec disables. A router release without
// smart-router #869 serves enabled collections only, and relays a request for one of these apis as a
// read, to one provider: a listed write there is not refused, as a disabled api is.
func disabledCollections(spec *spectypes.Spec) map[string][]string {
	var apis map[string][]string
	for _, collection := range spec.ApiCollections {
		if collection == nil || collection.Enabled {
			continue
		}
		apiInterface := collection.CollectionData.ApiInterface
		for _, api := range collection.Apis {
			if api == nil {
				continue
			}
			if apis == nil {
				apis = map[string][]string{}
			}
			if !contains(apis[apiInterface], api.Name) {
				apis[apiInterface] = append(apis[apiInterface], api.Name)
			}
		}
	}
	for _, names := range apis {
		sort.Strings(names)
	}
	return apis
}

func contains(names []string, name string) bool {
	for _, n := range names {
		if n == name {
			return true
		}
	}
	return false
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
		// Expansion writes the parents' collections into the specs it reads, so every run expands
		// from a fresh decoding of the spec's own import closure, never from a map another run used.
		forced, _, err := lock(raw, index, nil)
		if err != nil {
			out[index] = result{Error: err.Error()}
			continue
		}
		declared, _, err := lock(raw, index, func(api *spectypes.Api) { api.Category.Stateful = 0 })
		if err != nil {
			out[index] = result{Error: err.Error()}
			continue
		}
		present, expanded, err := lock(raw, index, func(api *spectypes.Api) { api.Category.Stateful = 0; api.Enabled = true })
		if err != nil {
			out[index] = result{Error: err.Error()}
			continue
		}
		out[index] = result{Forced: forced, Declared: declared, Present: present, DisabledCollections: disabledCollections(expanded)}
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
