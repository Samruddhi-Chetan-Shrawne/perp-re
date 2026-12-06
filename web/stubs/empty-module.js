// Stand-in for optional peer dependencies of @coinbase/cdp-sdk (the @x402/* payment packages), reached via
// wagmi's Base Account connector during server rendering. This app never runs those code paths; the one
// statically imported name throws if it ever is called.
export function toClientEvmSigner() {
  throw new Error("@x402/evm is not installed in this app");
}
