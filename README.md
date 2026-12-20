# Who offers permissioned EVM networks for banks? Evidence for two local checks

Scripts and raw output behind the article [Who offers permissioned EVM networks for banks?](https://medium.com/@bunnyyxtan/who-offers-permissioned-evm-networks-for-banks-24db69c33082).

**Short answer.** Banks can run permissioned EVM software themselves (Hyperledger Besu, Rayls Sovereign, Avalanche L1s, Polygon CDK), buy it managed (Kaleido, ZKsync Prividium), or join a network one operator runs (a Rayls Private Network). The main difference between them is where the permission check sits. This repo tests two of those checks on one machine.

All runs are dated 20 December 2026 (UTC). Everything ran locally with test keys. Nothing here touched a public network.

## Check 1. Hyperledger Besu account allowlist, on and off

One Besu 26.12.0 node, QBFT, chain id 1337, gas price zero. The allowlist holds one address. A fresh account gets 1 wei, so only a permission rule can stop it.

| Step | Allowlist on | Allowlist off |
|---|---|---|
| Listed account sends 1 wei | Accepted | Accepted |
| Fresh account sends 1 wei | Refused, `-32007: Sender account not authorized to send transactions` | Accepted |
| Fresh account deploys a 1-byte contract | Refused, same error | Accepted |

Raw output: [data/besu-allowlist-on-2026-12-20T13-46Z.txt](data/besu-allowlist-on-2026-12-20T13-46Z.txt), [data/besu-allowlist-off-2026-12-20T13-47Z.txt](data/besu-allowlist-off-2026-12-20T13-47Z.txt). Config: [besu/](besu/). Script: [checks.sh](checks.sh).

Limit. One node on one machine. Besu's docs say allowlists apply per node, so a node can still sync blocks that hold transactions from accounts outside its own list.

## Check 2. Rayls Private Network participant registry

The full local stack from Rayls' open-source CLI ([rayls-sovereign-cli](https://github.com/raylsnetwork/rayls-sovereign-cli), `rayls init --full --members 2 --public-chain local`): a Private Network Hub (a Besu chain) and two member chains, 12345 and 12346.

| Step | Result |
|---|---|
| Registry on the Hub | 3 entries, all active. Auditor 999, issuers 12345 and 12346 |
| Unregistered chain 424242 | `ParticipantCore: Participant not registered` |
| Operator sets 12346 inactive | Hub returns `ParticipantCore: Participant not in an active status` |
| Member 12345's own chain, `validateMessageParticipants(12345, 12346)` | Reverts with `ParticipantStorageReplicaV1__ParticipantNotActive(12346)` (selector `0x31d464a8`) about 4 s after the Hub transaction confirmed |
| Operator sets 12346 active again | Same call passes about 4 s after that transaction confirmed |
| A key with no Hub role calls `updateStatus` | Reverts with `RaylsAccessManaged__Unauthorized(address)` (selector `0xbb34f40c`), status unchanged |

The member chain's `MessageSender.participantValidator()` returns the same registry copy the script checks. In [rayls-sovereign-contracts](https://github.com/raylsnetwork/rayls-sovereign-contracts) at `ed88638`, `MessageSender.prepareMessage` calls `validateMessageParticipants` on that validator for every outgoing message (`src/rayls-protocol/modules/MessageSender.sol`).

Raw output of three runs: [data/hub-2026-12-20T13-47Z.txt](data/hub-2026-12-20T13-47Z.txt), [data/hub-2026-12-20T13-48Z.txt](data/hub-2026-12-20T13-48Z.txt), [data/hub-2026-12-20T13-49Z.txt](data/hub-2026-12-20T13-49Z.txt). Script: [hub_check.sh](hub_check.sh).

Limits. One machine, 1-second polling counted in whole seconds from the confirmed Hub transaction, three runs. One dev key (the stack's genesis key) holds every operator role. The check is a read call on the gate, so it shows the gate closing and opening. No cross-chain payment was sent. A real network with separate operators and relayers will have different timing.

## Versions

Image digests, container list and source commits are in [data/stack-versions.txt](data/stack-versions.txt). Source commits used: rayls-sovereign-cli `c356f92`, rayls-sovereign-contracts `ed88638`, axyl `6020d2c`. Tools: cast 1.7.1, Docker 29.9.3, WSL2 Ubuntu.

## Reproduce

Needs Docker, Compose v2.24+, Go 1.25+ and Foundry's `cast`.

Check 1. I re-ran these steps from a fresh clone of this repo on 20 Dec 2026 (WSL2 Ubuntu, Docker 29.9.3) and got the same `-32007` refusal.

```bash
docker run --rm -u $(id -u) -v $PWD/besu:/w -w /w hyperledger/besu:26.12.0 \
  operator generate-blockchain-config --config-file=qbftConfigFile.json --to=net --private-key-file-name=key
mkdir -p besu/node && cp besu/net/genesis.json besu/ && cp besu/net/keys/*/key* besu/node/ && cp besu/permissions_config.toml besu/node/
docker run -d --name besu-perm -u $(id -u) -p 127.0.0.1:8555:8545 -v $PWD/besu:/w hyperledger/besu:26.12.0 \
  --data-path=/w/node --genesis-file=/w/genesis.json \
  --permissions-accounts-config-file-enabled --permissions-accounts-config-file=/w/node/permissions_config.toml \
  --rpc-http-enabled --rpc-http-host=0.0.0.0 --rpc-http-api=ETH,NET,WEB3,QBFT --host-allowlist='*' --min-gas-price=0
./checks.sh besu-allowlist-on http://127.0.0.1:8555 <funded test key>
# then restart the node without the two --permissions flags and run again as besu-allowlist-off
```

The funded test key is the well-known local development key for `0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266`, which the genesis funds and the allowlist lists. Never use it on a real network.

Check 2.

```bash
git clone https://github.com/raylsnetwork/rayls-sovereign-cli && cd rayls-sovereign-cli && go build -o rayls .
./rayls init --full --members 2 --public-chain local --no-blockscout
OPERATOR_KEY=<stack genesis key> MEMBER_RPC=http://127.0.0.1:8545 \
MEMBER_REGISTRY=<PRIVACY_NODE_A_DEPLOYMENT_PROXY_REGISTRY from the stack's .A.env> ./hub_check.sh
./rayls down -v
```

The Hub registry address in the script is the one this stack deployed. Read it from the generated env files if your run differs.
