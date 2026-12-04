// Writes the guillotine/*.json contracts as blockchain tests for the EVM blocks tier: blocktests/eest/contract/<name>.json and
// its no-block twin. A driver contract calls the workload's contract with its calldata in a loop, reverts when a call fails and stores
// keccak256(output), so a client that returns another output or uses other gas fails the block. usage: go run . <workloads dir> <blocktests dir>
package main

import (
	"encoding/json"
	"fmt"
	"math/big"
	"os"
	"path/filepath"
	"strings"

	"github.com/ethereum/go-ethereum/common"
	"github.com/ethereum/go-ethereum/common/hexutil"
	"github.com/ethereum/go-ethereum/consensus/beacon"
	"github.com/ethereum/go-ethereum/consensus/ethash"
	"github.com/ethereum/go-ethereum/core"
	"github.com/ethereum/go-ethereum/core/types"
	"github.com/ethereum/go-ethereum/crypto"
	"github.com/ethereum/go-ethereum/params"
	"github.com/ethereum/go-ethereum/rlp"
)

type workload struct {
	Name, Hardfork string
	Block          struct{ Timestamp hexutil.Uint64 }
	Accounts       []struct {
		Address common.Address
		Balance *hexutil.Big
		Nonce   json.Number
		Code    hexutil.Bytes
		Storage [][2]common.Hash
	}
	Tx struct {
		To       common.Address
		Input    hexutil.Bytes
		GasLimit hexutil.Uint64 `json:"gas_limit"`
	}
}

// calls per tx, txs per block and copies of the block per file, so that a file outlasts every client's start-up. Every copy starts from the
// workload's own prestate; snailtracer grows its storage, so it runs one call per block.
var shape = map[string][3]int{"snailtracer": {1, 1, 24}, "burntpix": {1, 1, 16}, "uniswap_v3_pool": {1000, 9, 8}, "fibonacci": {250, 9, 8}}

func check(err error) {
	if err != nil {
		panic(err)
	}
}

func driver(to common.Address, n int) []byte {
	b := []byte{0x36, 0x5f, 0x5f, 0x37, 0x63, byte(n >> 24), byte(n >> 16), byte(n >> 8), byte(n)} // calldatacopy(0,0,size); push n
	loop := byte(len(b))
	b = append(b, 0x5b, 0x5f, 0x5f, 0x36, 0x5f, 0x5f, 0x73)
	b = append(b, to[:]...)
	b = append(b, 0x5a, 0xf1, 0x15, 0x60, 0, 0x57) // call; iszero; jumpi fail
	fix := len(b) - 2
	b = append(b, 0x60, 1, 0x90, 0x03, 0x80, 0x60, loop, 0x57)                // n-1; jumpi loop
	b = append(b, 0x3d, 0x5f, 0x5f, 0x3e, 0x3d, 0x5f, 0x20, 0x5f, 0x55, 0x00) // sstore(0, keccak(returndata))
	b[fix] = byte(len(b))
	return append(b, 0x5b, 0x5f, 0x5f, 0xfd)
}

func main() {
	key, _ := crypto.HexToECDSA("45a915e4d060149eb4365960e6a7a45f334393093061116b197e3240065ff2d8") // the EEST test account
	sender, drv := crypto.PubkeyToAddress(key.PublicKey), common.HexToAddress("0xd1e0000000000000000000000000000000000001")
	files, _ := filepath.Glob(filepath.Join(os.Args[1], "*.json"))
	for _, f := range files {
		raw, err := os.ReadFile(f)
		check(err)
		var w workload
		check(json.Unmarshal(raw, &w))
		sh, ok := shape[w.Name]
		if !ok {
			panic("no shape for " + w.Name)
		}
		zero := uint64(0)
		cfg := *params.AllEthashProtocolChanges
		cfg.ChainID, cfg.TerminalTotalDifficulty, cfg.MergeNetsplitBlock = big.NewInt(1), big.NewInt(0), big.NewInt(0)
		cfg.ShanghaiTime, cfg.CancunTime, cfg.BlobScheduleConfig = &zero, &zero, params.DefaultBlobSchedule
		cfg.PragueTime, cfg.OsakaTime = nil, nil
		alloc := types.GenesisAlloc{params.BeaconRootsAddress: {Nonce: 1, Code: params.BeaconRootsCode, Balance: big.NewInt(0)}}
		if w.Hardfork == "OSAKA" {
			cfg.PragueTime, cfg.OsakaTime = &zero, &zero
			for a, c := range map[common.Address][]byte{params.HistoryStorageAddress: params.HistoryStorageCode, params.WithdrawalQueueAddress: params.WithdrawalQueueCode, params.ConsolidationQueueAddress: params.ConsolidationQueueCode} {
				alloc[a] = types.Account{Nonce: 1, Code: c, Balance: big.NewInt(0)}
			}
		} else if w.Hardfork != "CANCUN" {
			panic("fork " + w.Hardfork)
		}
		for _, a := range w.Accounts {
			n, _ := a.Nonce.Int64()
			if a.Balance.ToInt().Sign() == 0 && n == 0 && len(a.Code) == 0 {
				continue
			}
			acc := types.Account{Nonce: uint64(n), Balance: a.Balance.ToInt(), Code: a.Code, Storage: map[common.Hash]common.Hash{}}
			for _, s := range a.Storage {
				acc.Storage[s[0]] = s[1]
			}
			alloc[a.Address] = acc
		}
		alloc[sender] = types.Account{Balance: new(big.Int).Lsh(big.NewInt(1), 100)}
		alloc[drv] = types.Account{Nonce: 1, Balance: big.NewInt(0), Code: driver(w.Tx.To, sh[0])}
		ts := uint64(0)
		if uint64(w.Block.Timestamp) > 10 {
			ts = uint64(w.Block.Timestamp) - 10
		}
		g := &core.Genesis{Config: &cfg, Alloc: alloc, GasLimit: 1e12, BaseFee: big.NewInt(7), Difficulty: big.NewInt(0), Timestamp: ts}
		_, blocks, receipts := core.GenerateChainWithGenesis(g, beacon.New(ethash.NewFaker()), 1, func(_ int, b *core.BlockGen) {
			b.SetPoS()
			for i := range sh[1] {
				tx, err := types.SignNewTx(key, types.LatestSigner(&cfg), &types.LegacyTx{Nonce: uint64(i), GasPrice: big.NewInt(10), Gas: uint64(w.Tx.GasLimit), To: &drv, Data: w.Tx.Input})
				check(err)
				b.AddTx(tx)
			}
		})
		for i, r := range receipts[0] {
			if r.Status != 1 {
				panic(fmt.Sprintf("%s tx %d failed, gas %d", w.Name, i, r.GasUsed))
			}
		}
		blk, gen := blocks[0], g.ToBlock()
		t := fixture(w, gen, blk, alloc, sender)
		name := "contract/" + w.Name + ".json"
		write(filepath.Join(os.Args[2], "eest", name), t, sh[2])
		t["blocks"], t["lastblockhash"], t["postState"] = []any{}, gen.Hash(), t["pre"]
		delete(t, "postStateHash")
		write(filepath.Join(os.Args[2], "eest-twin", name), t, sh[2])
		fmt.Printf("%s: %d tx x %d calls, block gas %d (tx %d)\n", w.Name, sh[1], sh[0], blk.GasUsed(), receipts[0][0].GasUsed)
	}
}

func write(path string, t map[string]any, copies int) {
	out := map[string]any{}
	for i := range copies {
		out[fmt.Sprintf("%s#%d", strings.TrimSuffix(filepath.Base(path), ".json"), i)] = t
	}
	b, err := json.Marshal(out)
	check(err)
	check(os.MkdirAll(filepath.Dir(path), 0o755))
	check(os.WriteFile(path, b, 0o644))
}

func hx(v *big.Int) string { // even-length hex: erigon's fixture parser takes no odd length
	s := v.Text(16)
	if len(s)%2 == 1 {
		s = "0" + s
	}
	return "0x" + s
}
func hu(v uint64) string { return hx(new(big.Int).SetUint64(v)) }

func header(h *types.Header) map[string]any {
	m := map[string]any{"parentHash": h.ParentHash, "uncleHash": h.UncleHash, "coinbase": h.Coinbase, "stateRoot": h.Root, "transactionsTrie": h.TxHash,
		"receiptTrie": h.ReceiptHash, "bloom": h.Bloom, "difficulty": hx(h.Difficulty), "number": hx(h.Number), "gasLimit": hu(h.GasLimit), "gasUsed": hu(h.GasUsed),
		"timestamp": hu(h.Time), "extraData": hexutil.Bytes(h.Extra), "mixHash": h.MixDigest, "nonce": h.Nonce, "baseFeePerGas": hx(h.BaseFee),
		"withdrawalsRoot": h.WithdrawalsHash, "blobGasUsed": hu(*h.BlobGasUsed), "excessBlobGas": hu(*h.ExcessBlobGas), "parentBeaconBlockRoot": h.ParentBeaconRoot, "hash": h.Hash()}
	if h.RequestsHash != nil {
		m["requestsHash"] = h.RequestsHash
	}
	return m
}

func fixture(w workload, gen, blk *types.Block, alloc types.GenesisAlloc, sender common.Address) map[string]any {
	enc := func(v any) hexutil.Bytes { b, err := rlp.EncodeToBytes(v); check(err); return b }
	pre := map[string]any{}
	for a, c := range alloc {
		st := map[string]string{}
		for k, v := range c.Storage {
			if v != (common.Hash{}) {
				st[hx(k.Big())] = hx(v.Big())
			}
		}
		pre[strings.ToLower(a.Hex())] = map[string]any{"nonce": hu(c.Nonce), "balance": hx(c.Balance), "code": hexutil.Bytes(c.Code), "storage": st}
	}
	txs := []any{}
	for _, tx := range blk.Transactions() {
		v, r, s := tx.RawSignatureValues()
		txs = append(txs, map[string]any{"type": "0x00", "chainId": "0x01", "nonce": hu(tx.Nonce()), "gasPrice": hx(tx.GasPrice()), "gasLimit": hu(tx.Gas()), "to": strings.ToLower(tx.To().Hex()),
			"value": "0x00", "data": hexutil.Bytes(tx.Data()), "v": hx(v), "r": hx(r), "s": hx(s), "sender": strings.ToLower(sender.Hex())})
	}
	network := map[string]string{"CANCUN": "Cancun", "OSAKA": "Osaka"}[w.Hardfork]
	sched := map[string]any{"Cancun": map[string]string{"target": "0x03", "max": "0x06", "baseFeeUpdateFraction": "0x32f0ed"}}
	if network == "Osaka" {
		for _, f := range []string{"Prague", "Osaka"} {
			sched[f] = map[string]string{"target": "0x06", "max": "0x09", "baseFeeUpdateFraction": "0x4c6964"}
		}
	}
	return map[string]any{"network": network, "genesisBlockHeader": header(gen.Header()), "pre": pre, "postStateHash": blk.Root(), "lastblockhash": blk.Hash(),
		"config": map[string]any{"network": network, "chainid": "0x01", "blobSchedule": sched}, "genesisRLP": enc(gen), "sealEngine": "NoProof",
		"blocks": []any{map[string]any{"blockHeader": header(blk.Header()), "transactions": txs, "uncleHeaders": []any{}, "withdrawals": []any{}, "rlp": enc(blk), "blocknumber": "1"}}}
}
