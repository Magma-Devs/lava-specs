// bootmatrix boots the chains of a lava-specs tree the way a smart-router release boots them from
// a bundle folder (--bundled-spec-dir), up to the point where an endpoint dials its first provider (smart-router
// PRD for per-chain error classification, §5.6 and §8.2; MAG-5847).
//
// It is not built in this repository. spec_errors.yml copies it into a smart-router checkout at each
// router release it checks with and builds it there, so the bundle loader, the expansion, the boot
// check of the `errors` sections and the chain parsers are that release's own, never a copy kept here.
// check_boot_matrix.sh reads what it prints.
//
//	bootmatrix DIR [CHAINS-FILE|-]
//
// DIR's top-level *.json files are staged as a router image stages them (smart-router's
// scripts/fetch-lava-specs.sh: those files and a SPEC_COMMIT beside them) and loaded as the router
// loads its bundle (staticspec.LoadSpecCatalog with no --use-static-spec source). Then for each chain
// in CHAINS-FILE, one index per line (every spec in the catalog with "-" or none), and each interface
// the chain's expanded spec serves in an enabled collection, it runs what CreateSmartRouterEndpoint
// runs for that endpoint before it dials anything: a chain parser for the interface
// (chainlib.NewChainParser), then staticspec.LoadSpecFromCatalog, which expands the spec with the
// write-method lock, runs the boot check of the chain's `errors` section and of every section it
// imports (specvalidate.Chain), and gives the parser the spec.
//
// It prints one JSON object:
//
//	{"chains": [{"chain", "interface", "outcome", "reason", "findings", "error"}, ...]}
//
// sorted by chain and interface, where outcome is
//
//	boots          the endpoint boots with the chain's errors section, or the chain has none
//	fallback       the endpoint boots, and the boot dropped the section: the chain runs on the
//	               router's own rules, smartrouter_spec_policy_fallback is 1 for reason, and
//	               findings are what the failing sections break
//	fails          the endpoint does not boot: error is why (the spec does not expand, or the
//	               parser refuses it)
//	no_interface   the chain's spec serves no interface in an enabled collection: no endpoint
//	absent         the chain is not in the catalog (the change deleted it)
//
// or {"error": "..."} when the bundle itself does not load: a router given DIR as its bundle would
// not start, whatever its chains.
package main

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"

	"github.com/magma-Devs/smart-router/protocol/chainlib"
	"github.com/magma-Devs/smart-router/protocol/routersession"
	"github.com/magma-Devs/smart-router/protocol/specvalidate"
	"github.com/magma-Devs/smart-router/protocol/staticspec"
	"github.com/magma-Devs/smart-router/utils"
)

// specCommit is the SPEC_COMMIT the staged bundle carries. scripts/fetch-lava-specs.sh writes the
// lava-specs commit it fetched; the loader only needs a commit id, and what this run boots is DIR,
// whatever its commit.
const specCommit = "0000000000000000000000000000000000000000"

type entry struct {
	Chain     string                 `json:"chain"`
	Interface string                 `json:"interface"`
	Outcome   string                 `json:"outcome"`
	Reason    string                 `json:"reason,omitempty"`
	Findings  []specvalidate.Finding `json:"findings,omitempty"`
	Error     string                 `json:"error,omitempty"`
}

type report struct {
	Chains []entry `json:"chains"`
	Error  string  `json:"error,omitempty"`
}

func main() {
	if len(os.Args) < 2 || len(os.Args) > 3 {
		fmt.Fprintln(os.Stderr, "usage: bootmatrix DIR [CHAINS-FILE|-]")
		os.Exit(2)
	}
	chainsFile := "-"
	if len(os.Args) == 3 {
		chainsFile = os.Args[2]
	}
	out, err := run(os.Args[1], chainsFile)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}
	encoder := json.NewEncoder(os.Stdout)
	encoder.SetIndent("", "  ")
	if err := encoder.Encode(out); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}
}

// run is the report for dir, or an error when the input itself can't be read: dir isn't a folder, or
// chainsFile can't be read.
func run(dir, chainsFile string) (report, error) {
	// The boot's own lines (each chain's expansion, each dropped section) go to stderr; the report
	// carries what they say.
	utils.SetGlobalLoggingLevel("error")

	bundle, err := os.MkdirTemp("", "bootmatrix-bundle-")
	if err != nil {
		return report{}, err
	}
	defer os.RemoveAll(bundle)
	if err := stage(dir, bundle); err != nil {
		return report{}, err
	}

	var wanted []string
	if chainsFile != "-" {
		if wanted, err = readChains(chainsFile); err != nil {
			return report{}, err
		}
	}

	catalog, err := staticspec.LoadSpecCatalog(context.Background(), bundle, nil, "", "")
	if err != nil {
		// The loader names the folder it read: the staged copy, which is gone once this returns.
		return report{Chains: []entry{}, Error: strings.ReplaceAll(err.Error(), bundle, dir)}, nil
	}
	if chainsFile == "-" {
		for index := range catalog.Specs {
			wanted = append(wanted, index)
		}
	}
	sort.Strings(wanted)

	out := report{Chains: []entry{}}
	for _, chain := range wanted {
		out.Chains = append(out.Chains, boot(catalog, chain)...)
	}
	return out, nil
}

// stage copies dir's top-level *.json files into bundle with a SPEC_COMMIT beside them, as
// scripts/fetch-lava-specs.sh stages lava-specs: what sits below the top level is tooling, never the
// catalog.
func stage(dir, bundle string) error {
	files, err := filepath.Glob(filepath.Join(dir, "*.json"))
	if err != nil {
		return err
	}
	if info, err := os.Stat(dir); err != nil || !info.IsDir() {
		return fmt.Errorf("not a directory: %s", dir)
	}
	for _, file := range files {
		if err := copyFile(file, filepath.Join(bundle, filepath.Base(file))); err != nil {
			return err
		}
	}
	return os.WriteFile(filepath.Join(bundle, "SPEC_COMMIT"), []byte(specCommit+"\n"), 0o600)
}

func copyFile(from, to string) error {
	in, err := os.Open(from)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.Create(to)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, in); err != nil {
		out.Close()
		return err
	}
	return out.Close()
}

func readChains(path string) ([]string, error) {
	file, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	seen := map[string]bool{}
	var chains []string
	scanner := bufio.NewScanner(file)
	for scanner.Scan() {
		chain := strings.TrimSpace(scanner.Text())
		if chain != "" && !seen[chain] {
			seen[chain] = true
			chains = append(chains, chain)
		}
	}
	return chains, scanner.Err()
}

// boot is the chain's endpoints, one per interface its expanded spec serves in an enabled collection,
// each booted as CreateSmartRouterEndpoint boots it up to its first dial.
func boot(catalog *staticspec.SpecCatalog, chain string) []entry {
	if _, ok := catalog.Specs[chain]; !ok {
		return []entry{{Chain: chain, Outcome: "absent"}}
	}
	spec, err := staticspec.ExpandedSpec(catalog, chain)
	if err != nil {
		return []entry{{Chain: chain, Outcome: "fails", Error: err.Error()}}
	}
	served := map[string]bool{}
	for _, collection := range spec.ApiCollections {
		if collection != nil && collection.Enabled && collection.CollectionData.ApiInterface != "" {
			served[collection.CollectionData.ApiInterface] = true
		}
	}
	if len(served) == 0 {
		return []entry{{Chain: chain, Outcome: "no_interface"}}
	}
	interfaces := make([]string, 0, len(served))
	for apiInterface := range served {
		interfaces = append(interfaces, apiInterface)
	}
	sort.Strings(interfaces)

	entries := make([]entry, 0, len(interfaces))
	for _, apiInterface := range interfaces {
		result := entry{Chain: chain, Interface: apiInterface}
		parser, err := chainlib.NewChainParser(apiInterface)
		if err != nil {
			result.Outcome, result.Error = "fails", err.Error()
			entries = append(entries, result)
			continue
		}
		load, err := staticspec.LoadSpecFromCatalog(parser, catalog, routersession.RPCEndpoint{ChainID: chain, ApiInterface: apiInterface})
		switch {
		case err != nil:
			result.Outcome, result.Error = "fails", err.Error()
		case load.PolicyFallbackReason() != "":
			result.Outcome, result.Reason, result.Findings = "fallback", load.PolicyFallbackReason(), load.Policy.Findings
		default:
			result.Outcome = "boots"
		}
		entries = append(entries, result)
	}
	return entries
}
