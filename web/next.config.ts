import path from "node:path";
import type { NextConfig } from "next";

const nextConfig: NextConfig = {
  /* config options here */
  cacheComponents: true,
  partialPrefetching: true,
  turbopack: {
    // Repo root, so lib/contracts.ts can import ABIs from ../contracts/out (outside web/).
    root: path.join(__dirname, ".."),
    // Optional peers of @coinbase/cdp-sdk (x402 payments), never executed here; see stubs/empty-module.js.
    resolveAlias: Object.fromEntries(
      ["@x402/core/client", "@x402/evm", "@x402/evm/exact/client", "@x402/evm/upto/client", "@x402/svm/exact/client"].map(
        (m) => [m, "./stubs/empty-module.js"],
      ),
    ),
    rules: {
      "*.css": {
        loaders: ["@tailwindcss/turbopack"],
        as: "*.css",
      },
    },
  },
};

export default nextConfig;
