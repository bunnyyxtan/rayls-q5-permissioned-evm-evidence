#!/usr/bin/env bash
# Three account-permission checks against an EVM JSON-RPC endpoint.
# Usage: ./checks.sh <label> <rpc-url> <funded-private-key>
# Writes raw output to data/<label>-<UTC time>.txt
# Sends test transactions, so only point it at a local chain you started yourself.
set -u
LABEL=$1; RPC=$2; KEY=$3
CAST=${CAST:-cast}
OUT=data/$LABEL-$(date -u +%Y-%m-%dT%H-%MZ).txt
mkdir -p data
exec > >(tee "$OUT") 2>&1

echo "== $LABEL  rpc=$RPC  run=$(date -u +%FT%TZ)"
for m in web3_clientVersion eth_chainId eth_gasPrice eth_blockNumber; do
  echo "$m: $($CAST rpc --rpc-url "$RPC" $m 2>&1)"
done
FUNDED=$($CAST wallet address --private-key "$KEY")
echo "funded account: $FUNDED balance: $($CAST balance "$FUNDED" --rpc-url "$RPC")"

# A fresh key that nobody allowlisted and nobody funded.
NEW_KEY=$($CAST wallet new --json | sed -n 's/.*"private_key": *"\([^"]*\)".*/\1/p')
NEW=$($CAST wallet address --private-key "$NEW_KEY")
echo "fresh account: $NEW balance: $($CAST balance "$NEW" --rpc-url "$RPC")"

send() { # name key to-or-create data
  echo "-- $1"
  if [ "$3" = create ]; then
    $CAST send --rpc-url "$RPC" --private-key "$2" --legacy --gas-price 0 --gas-limit 30000000 --create "$4" 2>&1 \
      | grep -E "^status|contractAddress|gasUsed|blockNumber|transactionHash|rror" | head -8
  else
    $CAST send --rpc-url "$RPC" --private-key "$2" --legacy --gas-price 0 --gas-limit 21000 "$3" --value 1 2>&1 \
      | grep -E "^status|gasUsed|blockNumber|transactionHash|rror" | head -8
  fi
}

# Check 1: a zero-fee transfer from the funded (allowlisted) account.
send "1 funded account, gas price 0, send 1 wei" "$KEY" "$NEW"
# Check 2: the fresh account tries the same. It holds 1 wei now, and gas
# costs nothing, so only a permission rule can stop it.
send "2 fresh account, gas price 0, send 1 wei" "$NEW_KEY" "$FUNDED"
# Check 3: can the fresh account deploy a contract?
# Init code PUSH1 1 PUSH1 0 RETURN deploys a 1-byte contract.
send "3 fresh account deploys a 1-byte contract" "$NEW_KEY" create 0x60016000f3
echo "== done $(date -u +%FT%TZ)  saved $OUT"
