// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @notice Rolling spend window. Bucket size = ceil(windowSecs / 24) (hourly for a 24h window). 25 buckets are kept so
///         a spend stays counted for at least the full window (a bucket is only dropped once it lies entirely
///         outside the window), never shorter.
library RollingWindow {
    uint256 internal constant PARTS = 24;
    uint256 internal constant BUCKETS = 25;

    struct Buckets {
        uint64[25] slot;
        uint128[25] amt;
    }

    function add(Buckets storage b, uint256 ts, uint32 windowSecs, uint128 amount) internal {
        uint256 bs = (uint256(windowSecs) + PARTS - 1) / PARTS;
        uint64 s = uint64(ts / bs);
        uint256 i = s % BUCKETS;
        if (b.slot[i] != s) {
            b.slot[i] = s;
            b.amt[i] = 0;
        }
        b.amt[i] += amount;
    }

    function sum(Buckets storage b, uint256 ts, uint32 windowSecs) internal view returns (uint128 total) {
        uint256 bs = (uint256(windowSecs) + PARTS - 1) / PARTS;
        uint64 cur = uint64(ts / bs);
        for (uint256 i; i < BUCKETS; ++i) {
            uint64 s = b.slot[i];
            if (s <= cur && s + BUCKETS > cur) total += b.amt[i];
        }
    }
}
