// Writes the <workloads dir>/*.json state tests as blockchain tests for the EVM blocks tier: blocktests/eest/contract/<name>.json and its
// no-block twin. The workload's caller gets a driver contract that calls the workload's contract with its calldata in a loop, reverts when a
// call fails and stores keccak256(output), so a client that returns another output or uses other gas fails the block. Calls from other
// contracts to the driver stop at once, as at an account without code. A file with several inputs gives one workload per labeled input.
// usage: go run . <workloads dir> <blocktests dir> [name prefix]
//
//	go run . deploy <solc .bin file> <calldata hex>: a state test whose prestate is the contract after its constructor
//	go run . dos <blocktests dir>: dos_jumpdest_24kb, see jumpdestTest
package main

import (
	"crypto/ecdsa"
	"encoding/json"
	"fmt"
	"math/big"
	"os"
	"path/filepath"
	"strings"

	"github.com/ethereum/go-ethereum/common"
	"github.com/ethereum/go-ethereum/common/hexutil"
	"github.com/ethereum/go-ethereum/common/math"
	"github.com/ethereum/go-ethereum/consensus/beacon"
	"github.com/ethereum/go-ethereum/consensus/ethash"
	"github.com/ethereum/go-ethereum/core"
	"github.com/ethereum/go-ethereum/core/tracing"
	"github.com/ethereum/go-ethereum/core/types"
	"github.com/ethereum/go-ethereum/core/vm"
	"github.com/ethereum/go-ethereum/core/vm/runtime"
	"github.com/ethereum/go-ethereum/crypto"
	"github.com/ethereum/go-ethereum/params"
	"github.com/ethereum/go-ethereum/rlp"
)

type stateTest struct {
	Info struct{ Labels map[string]string } `json:"_info"`
	Env  struct{ CurrentTimestamp math.HexOrDecimal64 }
	Pre  map[common.Address]struct {
		Balance *math.HexOrDecimal256
		Nonce   math.HexOrDecimal64
		Code    hexutil.Bytes
		Storage map[string]string // odd-length hex, which the genesis parser rejects
	}
	Transaction struct {
		Data       []hexutil.Bytes
		To, Sender common.Address
	}
	Post map[string]json.RawMessage
}

func check(err error) {
	if err != nil {
		panic(err)
	}
}

func driver(to common.Address, n int) []byte {
	b := []byte{0x32, 0x33, 0x14, 0x60, 7, 0x57, 0x00, 0x5b}                                   // if origin != caller: stop
	b = append(b, 0x36, 0x5f, 0x5f, 0x37, 0x63, byte(n>>24), byte(n>>16), byte(n>>8), byte(n)) // calldatacopy(0,0,size); push n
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

// revertingDriver is driver for a workload that moves its own state: each call runs in a frame of the driver itself that reverts with the
// call's output, so every call starts from the prestate. A failed call ends that frame without a revert, which stops the loop.
func revertingDriver(to common.Address, n int) []byte {
	a := []byte{0x33, 0x30, 0x14, 0x60, 0, 0x57} // if caller == address: goto inner
	inner := len(a) - 2
	a = append(a, 0x32, 0x33, 0x14, 0x60, 0, 0x57, 0x00, 0x5b) // if origin != caller: stop
	a[len(a)-4] = byte(len(a) - 1)
	a = append(a, 0x36, 0x5f, 0x5f, 0x37, 0x63, byte(n>>24), byte(n>>16), byte(n>>8), byte(n)) // calldatacopy(0,0,size); push n
	loop := byte(len(a))
	a = append(a, 0x5b, 0x5f, 0x5f, 0x36, 0x5f, 0x5f, 0x30, 0x5a, 0xf1, 0x60, 0, 0x57) // call self; jumpi fail
	fail := len(a) - 2
	a = append(a, 0x60, 1, 0x90, 0x03, 0x80, 0x60, loop, 0x57)                // n-1; jumpi loop
	a = append(a, 0x3d, 0x5f, 0x5f, 0x3e, 0x3d, 0x5f, 0x20, 0x5f, 0x55, 0x00) // sstore(0, keccak(returndata))
	a[fail] = byte(len(a))
	a = append(a, 0x5b, 0x5f, 0x5f, 0xfd)
	a[inner] = byte(len(a))
	a = append(a, 0x5b, 0x36, 0x5f, 0x5f, 0x37, 0x5f, 0x5f, 0x36, 0x5f, 0x5f, 0x73)
	a = append(a, to[:]...)
	a = append(a, 0x5a, 0xf1, 0x60, 0, 0x57, 0x00, 0x5b) // call; if failed: stop
	a[len(a)-4] = byte(len(a) - 1)
	return append(a, 0x3d, 0x5f, 0x5f, 0x3e, 0x3d, 0x5f, 0xfd) // revert(returndata)
}

func main() {
	if os.Args[1] == "deploy" {
		deploy(os.Args[2], os.Args[3])
		return
	}
	key, _ := crypto.HexToECDSA("45a915e4d060149eb4365960e6a7a45f334393093061116b197e3240065ff2d8") // the EEST test account
	sender := crypto.PubkeyToAddress(key.PublicKey)
	files, _ := filepath.Glob(filepath.Join(os.Args[1], "*.json"))
	if os.Args[1] == "dos" {
		generate("dos_jumpdest_24kb", jumpdestTest(100, 1000), nil, key, sender, os.Args[2])
		return
	}
	prefix := ""
	if len(os.Args) > 3 {
		prefix = os.Args[3]
	}
	for _, f := range files {
		raw, err := os.ReadFile(f)
		check(err)
		var tests map[string]stateTest
		check(json.Unmarshal(raw, &tests))
		if len(tests) != 1 {
			panic(f + ": not one test")
		}
		var st stateTest
		for _, st = range tests {
		}
		for i, data := range st.Transaction.Data {
			name := prefix + strings.TrimSuffix(filepath.Base(f), ".json")
			if len(st.Transaction.Data) > 1 {
				name += "_" + st.Info.Labels[fmt.Sprint(i)]
			}
			generate(name, st, data, key, sender, os.Args[2])
		}
	}
}

func generate(name string, st stateTest, data []byte, key *ecdsa.PrivateKey, sender common.Address, out string) {
	network := ""
	for network = range st.Post {
	}
	if st.Transaction.Sender == sender { // the signing account must stay an EOA, so the driver goes elsewhere
		st.Transaction.Sender = common.HexToAddress("0xd71e700000000000000000000000000000000001")
	}
	zero := uint64(0)
	cfg := *params.AllEthashProtocolChanges
	cfg.ChainID, cfg.TerminalTotalDifficulty, cfg.MergeNetsplitBlock = big.NewInt(1), big.NewInt(0), big.NewInt(0)
	cfg.ShanghaiTime, cfg.CancunTime, cfg.BlobScheduleConfig = &zero, &zero, params.DefaultBlobSchedule
	cfg.PragueTime, cfg.OsakaTime = nil, nil
	alloc := types.GenesisAlloc{params.BeaconRootsAddress: {Nonce: 1, Code: params.BeaconRootsCode, Balance: big.NewInt(0)}}
	txGas := uint64(1 << 30)
	if network == "Osaka" {
		cfg.PragueTime, cfg.OsakaTime, txGas = &zero, &zero, params.MaxTxGas
		for a, c := range map[common.Address][]byte{params.HistoryStorageAddress: params.HistoryStorageCode, params.WithdrawalQueueAddress: params.WithdrawalQueueCode, params.ConsolidationQueueAddress: params.ConsolidationQueueCode} {
			alloc[a] = types.Account{Nonce: 1, Code: c, Balance: big.NewInt(0)}
		}
	} else if network == "London" { // ipsilon/evm-benchmarks; its code runs the same under Cancun
		network = "Cancun"
	} else if network != "Cancun" {
		panic(name + ": fork " + network)
	}
	for a, acc := range st.Pre {
		c := types.Account{Nonce: uint64(acc.Nonce), Balance: (*big.Int)(acc.Balance), Code: acc.Code, Storage: map[common.Hash]common.Hash{}}
		for k, v := range acc.Storage {
			c.Storage[common.HexToHash(k)] = common.HexToHash(v)
		}
		if c.Balance.Sign() != 0 || c.Nonce != 0 || len(c.Code) != 0 {
			alloc[a] = c
		}
	}
	alloc[sender] = types.Account{Balance: new(big.Int).Lsh(big.NewInt(1), 100)}
	ts := uint64(0)
	if uint64(st.Env.CurrentTimestamp) > 10 {
		ts = uint64(st.Env.CurrentTimestamp) - 10
	}
	drive := driver
	build := func(calls, txs int) (*core.Genesis, *types.Block, types.Receipts, bool) {
		drv := alloc[st.Transaction.Sender]
		drv.Code, drv.Storage = drive(st.Transaction.To, calls), nil
		if drv.Balance == nil {
			drv.Balance = big.NewInt(0)
		}
		alloc[st.Transaction.Sender] = drv
		g := &core.Genesis{Config: &cfg, Alloc: alloc, GasLimit: 1e12, BaseFee: big.NewInt(7), Difficulty: big.NewInt(0), Timestamp: ts}
		_, blocks, receipts := core.GenerateChainWithGenesis(g, beacon.New(ethash.NewFaker()), 1, func(_ int, b *core.BlockGen) {
			b.SetPoS()
			for i := range txs {
				tx, err := types.SignNewTx(key, types.LatestSigner(&cfg), &types.LegacyTx{Nonce: uint64(i), GasPrice: big.NewInt(10), Gas: txGas, To: &st.Transaction.Sender, Data: data})
				check(err)
				b.AddTx(tx)
			}
		})
		for _, r := range receipts[0] {
			if r.Status != 1 {
				return nil, nil, nil, false
			}
		}
		return g, blocks[0], receipts[0], true
	}
	// about 12M gas per tx (Osaka caps a tx at 16.7M) and 100M per block; one block per file copy, every copy starts from the prestate
	// a workload that moves its own state (a swap, a transfer) fails after enough calls: then every call is reverted
	size := func() (calls, txs int) {
		_, _, r1, ok1 := build(1, 1)
		_, _, r2, ok2 := build(2, 1)
		if !ok1 {
			panic(name + ": the first call failed")
		}
		one := int(r1[0].GasUsed)
		if ok2 {
			one = max(int(r2[0].GasUsed-r1[0].GasUsed), 1)
		}
		calls = max(12_000_000/one, 1)
		return calls, min(max(100_000_000/(calls*one), 1), 9)
	}
	calls, txs := size()
	g, blk, receipts, ok := build(calls, txs)
	if !ok {
		drive = revertingDriver
		calls, txs = size()
		if g, blk, receipts, ok = build(calls, txs); !ok {
			panic(name + ": a reverted call failed")
		}
	}
	codeBytes := 0
	for _, acc := range st.Pre {
		codeBytes += len(acc.Code)
	}
	copies := 8
	if txs == 1 {
		copies = 16
	}
	gen := g.ToBlock()
	t := fixture(network, gen, blk, alloc, sender)
	write(filepath.Join(out, "eest", "contract", name+".json"), t, copies)
	t["blocks"], t["lastblockhash"] = []any{}, gen.Hash()
	twin := "eest-twin"
	t["postState"] = t["pre"]
	if codeBytes > 1<<20 { // a postState copy of megabytes of code would double the twin's parse time: trie clients check the root instead
		delete(t, "postState")
		t["postStateHash"] = gen.Root()
		write(filepath.Join(out, twin, "contract", name+".json"), t, copies)
		twin = "eest-gevm-twin"
		// clients without a trie check the postState accounts one by one; a twin has no block, so one account checks it
		sender := strings.ToLower(sender.Hex())
		t["postState"] = map[string]any{sender: t["pre"].(map[string]any)[sender]}
	}
	delete(t, "postStateHash")
	write(filepath.Join(out, twin, "contract", name+".json"), t, copies)
	fmt.Printf("%s: %d tx x %d calls, block gas %d (tx %d), %d copies\n", name, txs, calls, blk.GasUsed(), receipts[0].GasUsed, copies)
}

// deploy runs the constructor and takes its storage from the SSTOREs it executes: the constructors here make no calls.
func deploy(binFile, calldata string) {
	bin, err := os.ReadFile(binFile)
	check(err)
	sender := common.HexToAddress("0xa94f5374fce5edbc8e2a8697c15331677e6ebf0b")
	storage := map[string]string{}
	sstore := func(_ uint64, op byte, _, _ uint64, scope tracing.OpContext, _ []byte, _ int, _ error) {
		if s := scope.StackData(); op == byte(vm.SSTORE) {
			storage[s[len(s)-1].Hex()] = s[len(s)-2].Hex()
		}
	}
	code, addr, _, err := runtime.Create(common.FromHex(strings.TrimSpace(string(bin))), &runtime.Config{Origin: sender, GasLimit: 1 << 30, EVMConfig: vm.Config{Tracer: &tracing.Hooks{OnOpcode: sstore}}})
	check(err)
	for k, v := range storage {
		if v == "0x0" {
			delete(storage, k)
		}
	}
	empty := map[string]string{}
	t := map[string]any{filepath.Base(binFile): map[string]any{
		"env": map[string]string{"currentTimestamp": "0x0"},
		"pre": map[string]any{
			sender.Hex(): map[string]any{"balance": "0x0", "nonce": "0x0", "code": "0x", "storage": empty},
			addr.Hex():   map[string]any{"balance": "0x0", "nonce": "0x1", "code": hexutil.Bytes(code), "storage": storage}},
		"transaction": map[string]any{"data": []string{"0x" + calldata}, "to": addr, "sender": sender},
		"post":        map[string]any{"Cancun": []any{}}}}
	b, err := json.MarshalIndent(t, "", " ")
	check(err)
	fmt.Println(string(b))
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

func fixture(network string, gen, blk *types.Block, alloc types.GenesisAlloc, sender common.Address) map[string]any {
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

// jumpdestTest: n distinct contracts of the maximum code size, PUSH2 t JUMP and then JUMPDESTs, as guillotine's dos_jumpdest_24kb;
// the JUMP makes clients that analyze lazily analyze the whole code, and t = 24575-i gives each contract its own code hash.
// Each call of the hub contract makes k calls, round robin over the n contracts, so after the first call of a tx each call is warm and
// costs little gas: a block repeats the analysis of the same few codes unless the client caches it.
func jumpdestTest(n, k int) stateTest {
	base, hub := new(big.Int).Lsh(big.NewInt(0xd051), 144), common.HexToAddress("0xd052000000000000000000000000000000000000")
	caller := "0xd053000000000000000000000000000000000000"
	pre := map[string]any{caller: map[string]any{"balance": "0x0", "nonce": "0x0", "code": "0x", "storage": map[string]string{}}}
	for i := range n {
		c := make([]byte, params.MaxCodeSize)
		for j := range c {
			c[j] = 0x5b
		}
		t := len(c) - 1 - i
		c[0], c[1], c[2], c[3] = 0x61, byte(t>>8), byte(t), 0x56
		pre[common.BigToAddress(new(big.Int).Add(base, big.NewInt(int64(i)))).Hex()] = map[string]any{"balance": "0x0", "nonce": "0x1", "code": hexutil.Bytes(c), "storage": map[string]string{}}
	}
	b := []byte{0x61, byte(k >> 8), byte(k)} // c = k
	loop := byte(len(b))
	b = append(b, 0x5b, 0x5f, 0x5f, 0x5f, 0x5f, 0x5f, 0x60, byte(n), 0x86, 0x06, 0x73) // retSize retOff argSize argOff value; c mod n
	b = append(b, common.BigToAddress(base).Bytes()...)
	b = append(b, 0x01, 0x5a, 0xf1, 0x50)                            // add; gas; call; pop
	b = append(b, 0x60, 1, 0x90, 0x03, 0x80, 0x60, loop, 0x57, 0x00) // c-1; jumpi loop; stop
	pre[hub.Hex()] = map[string]any{"balance": "0x0", "nonce": "0x1", "code": hexutil.Bytes(b), "storage": map[string]string{}}
	raw, err := json.Marshal(map[string]any{"env": map[string]string{"currentTimestamp": "0x0"}, "pre": pre,
		"transaction": map[string]any{"data": []string{"0x"}, "to": hub, "sender": caller}, "post": map[string]any{"Cancun": []any{}}})
	check(err)
	var st stateTest
	check(json.Unmarshal(raw, &st))
	return st
}
