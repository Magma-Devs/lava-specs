// writelock prints, for every spec in a lava-specs tree, the apis smart-router's write-method lock
// loads stateful although the spec leaves them non-stateful (smart-router PRD for per-chain error
// classification, §4.5 and §5.3; MAG-5846).
//
// It is not built in this repository. spec_errors.yml copies it into a smart-router checkout at a
// router release and builds it there, so the table (`specvalidate write-methods` exports the same
// one), an api's identity and the import expansion are that release's own, never a copy kept here.
// The workflow runs it over a PR's base and head and fails a write the lock forces only at head:
// the PR cleared or omitted `stateful` on an api the router's table lists. It also fails a listed
// write the base declares, enabled or disabled, that the head no longer has where the base had it:
// a request for it is then relayed as a read, to one provider (MAG-6081).
//
//	writelock DIR
//
// prints, per spec, five lists, each {"<where>": ["<api>", ...]}, and paths:
//
//	forced                the listed writes the spec leaves non-stateful, which the router loads
//	                      stateful anyway
//	declared              the listed writes the spec declares enabled, whatever their `stateful`
//	present               the listed writes the spec declares at all in an enabled collection,
//	                      enabled or not: the router refuses a request for a disabled one
//	                      (smart-router #490), so it is never relayed as a read
//	refused               every api of a disabled collection on a path no enabled collection
//	                      without an add-on serves: the router refuses a request for one as an api
//	                      it doesn't support
//	relayed_as_default    every api of a disabled collection on a path an enabled collection
//	                      without an add-on still serves, such as a disabled add-on collection
//	                      beside its base one: a router release without smart-router #869 relays a
//	                      request for one as Default-<api>, a read, to one provider
//	paths                 {"jsonrpc": ["<internal path>", ...]}: the internal paths of the spec's
//	                      enabled JSON-RPC collections, add-on ones included, the paths the
//	                      parser routes a request by
//
// or {"error": "..."} for a spec that does not expand. An api is named where a request for it
// arrives: on REST, the interface and verb, and the route (the collection's internal path, then
// the api's name), as the router's lock identifies a REST api; on every other interface, the
// interface and the collection's internal path when it has one, and the name, which is all the
// lock keys there. So a write a spec serves on two internal paths is two entries, and dropping it
// from one of them is a change (MAG-6081).
//
// On JSON-RPC, a request on the root url, or on a path the spec doesn't serve, is looked up by the
// api's name alone (jsonRPC.go ParseMsg keeps the path only when isValidInternalPath accepts it), and
// that key holds every enabled collection's api of the name, whatever its path (getServiceApis: the
// root collection's, else the first collection on a path to declare it; addServerApi: an enabled
// entry over a disabled one). So declared and present name an api of a JSON-RPC collection on a
// path at the bare interface too, and check_write_lock.sh looks a request on a path the head no
// longer serves up there: a version path retired while another collection still declares its
// writes is no change for the lock, and neither is a write the root drops that a path keeps.
//
// forced is what the lock changed: the apis it loads stateful that the expansion without it does
// not. declared and present come from the same lock, run over a copy of the spec's closure with
// every api's `stateful` cleared (and, for present, every api enabled): the lock then loads stateful
// exactly the listed writes the spec has in an enabled collection. It skips a disabled collection,
// so refused and relayed_as_default come from the expanded spec, every api of such a collection,
// write or not.
//
// DIR's top-level *.json files are the catalog, as the router's GitHub fetcher and specvalidate read
// it: what sits below is tooling, such as skill fixtures.
package main

import (
	"context"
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
	Forced           map[string][]string `json:"forced,omitempty"`
	Declared         map[string][]string `json:"declared,omitempty"`
	Present          map[string][]string `json:"present,omitempty"`
	Refused          map[string][]string `json:"refused,omitempty"`
	RelayedAsDefault map[string][]string `json:"relayed_as_default,omitempty"`
	Paths            map[string][]string `json:"paths,omitempty"`
	Error            string              `json:"error,omitempty"`
}

// lock expands index from a fresh decoding of its closure, with edit applied to every api first,
// and returns the spec as the write-method lock leaves it.
func lock(raw map[string]json.RawMessage, index string, edit func(*spectypes.Api)) (*spectypes.Spec, error) {
	catalog, err := closure(raw, index)
	if err != nil {
		return nil, err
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
	spec, _, err := keeper.ExpandSpecWithWriteLock(catalog, index)
	return spec, err
}

// unlocked expands index from a fresh decoding of its closure without the lock: the import
// expansion keeper.ExpandSpecWithWriteLock runs before it, the release's own types.DoExpandSpec.
func unlocked(raw map[string]json.RawMessage, index string) (*spectypes.Spec, error) {
	catalog, err := closure(raw, index)
	if err != nil {
		return nil, err
	}
	spec, found := catalog[index]
	if !found {
		return nil, fmt.Errorf("spec not found for chainId: %s", index)
	}
	getSpec := func(_ context.Context, index string) (spectypes.Spec, bool) {
		spec, found := catalog[index]
		return spec, found
	}
	inherit := map[string]bool{}
	if _, err := spectypes.DoExpandSpec(context.Background(), &spec, map[string]bool{index: true}, &inherit, spec.Index, getSpec); err != nil {
		return nil, fmt.Errorf("spec expand failed: %w", err)
	}
	return &spec, nil
}

// where names an api of a collection with data as the lists do: where a request for it arrives,
// and the api there.
func where(data spectypes.CollectionData, name string) (string, string) {
	parts := []string{data.ApiInterface}
	if data.ApiInterface == spectypes.APIInterfaceRest {
		if data.Type != "" {
			parts = append(parts, data.Type)
		}
		return strings.Join(parts, " "), data.InternalPath + name
	}
	if data.InternalPath != "" {
		parts = append(parts, data.InternalPath)
	}
	return strings.Join(parts, " "), name
}

// apiKey is one api of one collection of an expanded spec.
type apiKey struct {
	collection spectypes.CollectionData
	name       string
}

// statefulApis is every api of spec's collections loaded at keeper.StatefulAllProviders.
func statefulApis(spec *spectypes.Spec) map[apiKey]bool {
	out := map[apiKey]bool{}
	for _, collection := range spec.ApiCollections {
		if collection == nil {
			continue
		}
		for _, api := range collection.Apis {
			if api != nil && api.Category.Stateful == keeper.StatefulAllProviders {
				out[apiKey{collection.CollectionData, api.Name}] = true
			}
		}
	}
	return out
}

// listed names, by where, the apis of stateful that before does not hold. With bare, an api of a
// JSON-RPC collection on an internal path is named at the bare interface too, where a request on
// the root url, or on a path the spec doesn't serve, finds it.
func listed(stateful, before map[apiKey]bool, bare bool) map[string][]string {
	var out map[string][]string
	for key := range stateful {
		if before[key] {
			continue
		}
		at, api := where(key.collection, key.name)
		out = withApi(out, at, api)
		if bare && key.collection.ApiInterface == spectypes.APIInterfaceJsonRPC && key.collection.InternalPath != "" {
			out = withApi(out, spectypes.APIInterfaceJsonRPC, api)
		}
	}
	return out
}

// jsonrpcPaths is the internal paths of spec's enabled JSON-RPC collections, add-on ones included:
// the paths the parser routes a request by. A request on any other path is looked up by the api's
// name alone, as one on the root url is.
func jsonrpcPaths(spec *spectypes.Spec) map[string][]string {
	var out map[string][]string
	for _, collection := range spec.ApiCollections {
		if collection != nil && collection.Enabled && collection.CollectionData.ApiInterface == spectypes.APIInterfaceJsonRPC {
			out = withApi(out, spectypes.APIInterfaceJsonRPC, collection.CollectionData.InternalPath)
		}
	}
	return out
}

// path is where a request arrives: an interface, a connection type (a collection's `type`) and an
// internal path.
type path struct{ apiInterface, connectionType, internalPath string }

// disabledCollections sorts every api of the collections spec disables by what a router release
// without smart-router #869 does with a request for one. This is a small copy of the router's
// parser (protocol/chainlib), kept to its three steps: getServiceApis loads enabled collections
// only; defaultApiContainer files a method it doesn't list as Default-<method>, under its path's
// collection without an add-on; and getApiCollection refuses the request when no enabled collection
// holds that key. So on a path an enabled collection without an add-on serves, such as a disabled
// add-on collection beside its base one, the request is relayed, a read to one provider; on any
// other path it is refused, as a request for a disabled api is. On JSON-RPC, a path no enabled
// collection has at all is not one the parser routes by: a request on it is looked up by name
// (see paths), and check_write_lock.sh reads it there.
func disabledCollections(spec *spectypes.Spec) (relayed, refused map[string][]string) {
	served := map[path]bool{}
	for _, collection := range spec.ApiCollections {
		if collection != nil && collection.Enabled && collection.CollectionData.AddOn == "" {
			data := collection.CollectionData
			served[path{data.ApiInterface, data.Type, data.InternalPath}] = true
		}
	}
	for _, collection := range spec.ApiCollections {
		if collection == nil || collection.Enabled {
			continue
		}
		data := collection.CollectionData
		for _, api := range collection.Apis {
			if api == nil {
				continue
			}
			at, name := where(data, api.Name)
			if served[path{data.ApiInterface, data.Type, data.InternalPath}] {
				relayed = withApi(relayed, at, name)
			} else {
				refused = withApi(refused, at, name)
			}
		}
	}
	return relayed, refused
}

// withApi adds name under at, once, keeping the names sorted.
func withApi(apis map[string][]string, at, name string) map[string][]string {
	if apis == nil {
		apis = map[string][]string{}
	}
	if !contains(apis[at], name) {
		apis[at] = append(apis[at], name)
		sort.Strings(apis[at])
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

// report is index's lists. Expansion writes the parents' collections into the specs it reads, so
// every run expands from a fresh decoding of the spec's own import closure, never from a map
// another run used.
func report(raw map[string]json.RawMessage, index string) (result, error) {
	expanded, err := unlocked(raw, index)
	if err != nil {
		return result{}, err
	}
	locked, err := lock(raw, index, nil)
	if err != nil {
		return result{}, err
	}
	declared, err := lock(raw, index, func(api *spectypes.Api) { api.Category.Stateful = 0 })
	if err != nil {
		return result{}, err
	}
	present, err := lock(raw, index, func(api *spectypes.Api) { api.Category.Stateful = 0; api.Enabled = true })
	if err != nil {
		return result{}, err
	}
	relayed, refused := disabledCollections(expanded)
	return result{
		Forced:           listed(statefulApis(locked), statefulApis(expanded), false),
		Declared:         listed(statefulApis(declared), nil, true),
		Present:          listed(statefulApis(present), nil, true),
		Refused:          refused,
		RelayedAsDefault: relayed,
		Paths:            jsonrpcPaths(expanded),
	}, nil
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
		lists, err := report(raw, index)
		if err != nil {
			lists = result{Error: err.Error()}
		}
		out[index] = lists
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
