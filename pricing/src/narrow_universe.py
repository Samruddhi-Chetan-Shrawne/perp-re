"""The narrowed vault universe: HLP plus five publicly depositable vaults.

Addresses are the ones already resolved in fetch_vaults.py; the assert below keeps the two in sync.
"""

from fetch_vaults import VAULTS as _ALL_VAULTS

# (slug, display name, address)
NARROW_VAULTS = [
    ("hlp", "HLP", "0xdfc24b077bc1425ad1dea75bcb6f8158e10df303"),
    ("pf1", "PF1", "0xa1b6d8efbcb2fb750a84dbc05649fa4968034f04"),
    ("69-jump-street", "69 Jump Street", "0xa844d7ac9fa3424c4fd38a25baa23e460ec3e802"),
    ("elsewhere", "Elsewhere", "0x8fc7c0442e582bca195978c5a4fdec2e7c5bb0f7"),
    ("convexity", "+convexity", "0x5661a070eb13c7c55ac3210b2447d4bea426cbf5"),
    ("growi-hf", "Growi HF", "0x1e37a337ed460039d1b15bd3bc489de789768d5e"),
]

_known = {a for a, _, _ in _ALL_VAULTS}
assert all(a in _known for _, _, a in NARROW_VAULTS), "narrow universe address not in fetch_vaults.VAULTS"
