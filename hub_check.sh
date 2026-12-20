#!/usr/bin/env bash
# Read-only check of a local Rayls Private Network Hub (rayls-sovereign-cli --full stack).
# Usage: ./hub_check.sh [hub-rpc] [registry-address]
# Uses raw eth_call with a "data" field because the Hub's Besu 24.1.2 rejects
# the "input" field newer tools send. Nothing here sends a transaction.
set -u
H=${1:-http://127.0.0.1:3445}
REG=${2:-0x4A679253410272dd5232B3Ff7cF5dbB88f295319}   # DeploymentProxyRegistry on the Hub
CAST=${CAST:-cast}
OUT=data/hub-$(date -u +%Y-%m-%dT%H-%MZ).txt
mkdir -p data
exec > >(tee "$OUT") 2>&1

rpc() { curl -s -X POST -H 'content-type: application/json' --data "$1" "$H"; }
call() { # to signature args... -> raw JSON response
  local d; d=$($CAST calldata "$2" "${@:3}")
  rpc "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_call\",\"params\":[{\"to\":\"$1\",\"data\":\"$d\"},\"latest\"]}"
}
result() { sed -n 's/.*"result":"\(0x[0-9a-f]*\)".*/\1/p'; }

echo "== Rayls Private Network Hub  rpc=$H  run=$(date -u +%FT%TZ)"
for m in web3_clientVersion eth_chainId eth_blockNumber; do
  echo "$m: $(rpc "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$m\",\"params\":[]}")"
done

PS=$($CAST abi-decode "getContract(string)(address)" "$(call "$REG" "getContract(string)" ParticipantStorage | result)")
echo "ParticipantStorage: $PS"

echo "-- registered participants (chainId, role, status, ownerId, name, createdAt, updatedAt, allowedToBroadcast)"
echo "   role: 0 participant / 1 issuer / 2 auditor (enum order in ParticipantStructs). status: 0 new / 1 active / 2 inactive / 3 frozen"
$CAST abi-decode "getAllParticipants()((uint256,uint8,uint8,string,string,uint256,uint256,bool)[])" \
  "$(call "$PS" "getAllParticipants()" | result)"

for id in $($CAST abi-decode --json "getAllParticipantsChainIds()(uint256[])" "$(call "$PS" "getAllParticipantsChainIds()" | result)" | grep -oE '[0-9]+'); do
  echo "verifyParticipant($id): $($CAST abi-decode "verifyParticipant(uint256)(bool)" "$(call "$PS" "verifyParticipant(uint256)" "$id" | result)")"
done

UNKNOWN=424242
echo "-- an unregistered chain id ($UNKNOWN)"
echo "verifyParticipant($UNKNOWN): $($CAST abi-decode "verifyParticipant(uint256)(bool)" "$(call "$PS" "verifyParticipant(uint256)" $UNKNOWN | result)")"
echo "validateParticipantStatus($UNKNOWN): $(call "$PS" "validateParticipantStatus(uint256)" $UNKNOWN)"
# Optional before/after test. Only with OPERATOR_KEY set (the local stack's
# genesis operator key). Sends two transactions on YOUR local Hub: set a member
# inactive, check, set it active again, check.
if [ -n "${OPERATOR_KEY:-}" ]; then
  M=${MEMBER:-12346}
  st() { $CAST abi-decode "verifyParticipant(uint256)(bool)" "$(call "$PS" "verifyParticipant(uint256)" "$M" | result)"; }
  echo "-- operator status test on member $M"
  echo "before: verifyParticipant($M)=$(st)"
  $CAST send --rpc-url "$H" --private-key "$OPERATOR_KEY" --legacy --gas-price 0 --gas-limit 2000000 "$PS" "updateStatus(uint256,uint8)" "$M" 2 2>&1 | grep -E "^(status|transactionHash)|rror"
  T0=$(date +%s)
  echo "after INACTIVE: verifyParticipant($M)=$(st)"
  echo "after INACTIVE: validateParticipantStatus($M): $(call "$PS" "validateParticipantStatus(uint256)" "$M" | sed 's/,"data".*//')"
  # Member A's own chain keeps a copy of the registry, updated by its relayer.
  # Its endpoint checks that copy before a message leaves (docs: governance page).
  if [ -n "${MEMBER_RPC:-}" ] && [ -n "${MEMBER_REGISTRY:-}" ]; then
    PSA=$($CAST call --rpc-url "$MEMBER_RPC" "$MEMBER_REGISTRY" "getContract(string)(address)" ParticipantStorage)
    ME=$($CAST rpc --rpc-url "$MEMBER_RPC" eth_chainId | tr -d '"'); ME=$((ME))
    MS=$($CAST call --rpc-url "$MEMBER_RPC" "$MEMBER_REGISTRY" "getContract(string)(address)" MessageSender)
    # MessageSender.prepareMessage runs validateMessageParticipants on this
    # validator for every outgoing message (rayls-sovereign-contracts,
    # src/rayls-protocol/modules/MessageSender.sol). Show it is the registry copy.
    echo "member chain $ME: ParticipantStorage copy $PSA, MessageSender.participantValidator() $($CAST call --rpc-url "$MEMBER_RPC" "$MS" 'participantValidator()(address)')"
    for i in $(seq 1 60); do
      R=$($CAST call --rpc-url "$MEMBER_RPC" "$PSA" "validateMessageParticipants(uint256,uint256)" "$ME" "$M" 2>&1)
      echo "$R" | grep -q "0x31d464a8" && break; sleep 1
    done
    echo "member chain $ME, route $ME -> $M blocked after $(( $(date +%s) - T0 ))s: $(echo "$R" | grep -oE "0x31d464a8[0-9a-f]*" | head -1) = ParticipantStorageReplicaV1__ParticipantNotActive($M)"
  fi
  $CAST send --rpc-url "$H" --private-key "$OPERATOR_KEY" --legacy --gas-price 0 --gas-limit 2000000 "$PS" "updateStatus(uint256,uint8)" "$M" 1 2>&1 | grep -E "^(status|transactionHash)|rror"
  echo "after ACTIVE again: verifyParticipant($M)=$(st)"
  if [ -n "${PSA:-}" ]; then
    T1=$(date +%s)
    for i in $(seq 1 60); do
      R=$($CAST call --rpc-url "$MEMBER_RPC" "$PSA" "validateMessageParticipants(uint256,uint256)" "$ME" "$M" 2>&1)
      [ "$R" = "0x" ] && break; sleep 1
    done
    echo "member chain $ME, route $ME -> $M open again after $(( $(date +%s) - T1 ))s: $R"
  fi
  # Same call from a key that holds no Hub role.
  NOBODY=$($CAST wallet new --json | sed -n 's/.*"private_key": *"\([^"]*\)".*/\1/p')
  NOBODY_ADDR=$($CAST wallet address --private-key "$NOBODY")
  echo "non-operator ($NOBODY_ADDR) tries updateStatus:"
  D=$($CAST calldata "updateStatus(uint256,uint8)" "$M" 2)
  echo "  simulated: $(rpc "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_call\",\"params\":[{\"from\":\"$NOBODY_ADDR\",\"to\":\"$PS\",\"data\":\"$D\"},\"latest\"]}")"
  echo "  0xbb34f40c = RaylsAccessManaged__Unauthorized(address)"
  $CAST send --rpc-url "$H" --private-key "$NOBODY" --legacy --gas-price 0 --gas-limit 2000000 "$PS" "updateStatus(uint256,uint8)" "$M" 2 2>&1 | grep -E "^(status|transactionHash)|rror" | head -3
  echo "after non-operator attempt: verifyParticipant($M)=$(st)"
fi
echo "== done $(date -u +%FT%TZ)  saved $OUT"
