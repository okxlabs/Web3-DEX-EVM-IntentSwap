// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.24;

import "forge-std/Script.sol";
import "../src/Settlement.sol";
import "../src/libraries/OrderLib.sol";

contract VerifyOrder is Script {
    bytes32 constant EXPECTED = 0x094c4d35911cea667cfe3c58ca0d359ae52cd2668eaf13fbe966263cd35c5bb0;
    bytes32 constant DOMAIN_SEP = 0x0b0ac7cd3e1bc5f7d0f5362230942b1dd5f9b2ef17f2f0b92c4702624280de91;

    uint256 constant FROM = 1 << 255;
    uint256 constant TO = 1 << 254;
    uint256 constant TOB = 1 << 253;

    function run() external view {
        // Brute force: try all flag combinations for 3 commissions
        // Each commission can have: FROM, FROM|TOB, TO, TO|TOB
        uint256[4] memory flagOptions = [FROM, FROM | TOB, TO, TO | TOB];

        address[3] memory refs = [
            address(0x6eA08ca8F313d860808ef7431fc72c6FbcF4A72D),
            address(0x2c825Edb17c2C04983A481ebD2Da2a39424c7cB7),
            address(0x3474FBbc6e43dcB0398e2EaCbe1032Cced806742)
        ];
        uint256[3] memory feePercents = [uint256(3000000), uint256(1000000), uint256(5000000)];

        bytes32 ciTypeHash = OrderLib.COMMISSION_INFO_TYPE_HASH;

        // Also try different receiver and toAmt
        address[2] memory receivers = [address(0), address(0xd83be9ABa0C6A872056fa6871df59E4Ed1485D62)];
        uint256[2] memory toAmts = [uint256(2093157), uint256(0)];

        uint256 found = 0;

        for (uint256 f0 = 0; f0 < 4; f0++) {
            for (uint256 f1 = 0; f1 < 4; f1++) {
                for (uint256 f2 = 0; f2 < 4; f2++) {
                    // Compute ciHash
                    bytes32[] memory hashes = new bytes32[](3);
                    hashes[0] = keccak256(abi.encode(ciTypeHash, feePercents[0], refs[0], flagOptions[f0]));
                    hashes[1] = keccak256(abi.encode(ciTypeHash, feePercents[1], refs[1], flagOptions[f1]));
                    hashes[2] = keccak256(abi.encode(ciTypeHash, feePercents[2], refs[2], flagOptions[f2]));
                    bytes32 ciHash = keccak256(abi.encodePacked(hashes));

                    for (uint256 r = 0; r < 2; r++) {
                        for (uint256 t = 0; t < 2; t++) {
                            OrderLib.Data memory order;
                            order.fromTokenAddress = IERC20(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
                            order.toTokenAddress = IERC20(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
                            order.owner = 0xd83be9ABa0C6A872056fa6871df59E4Ed1485D62;
                            order.receiver = receivers[r];
                            order.fromTokenAmount = 1000000000000000;
                            order.toTokenAmount = toAmts[t];
                            order.validTo = 1774258453;
                            order.appData = 0xb44dd4943b8f671e3e555b6e0fb8a882fd4c81d2bf2fbe27bf2bc76794d6f1ce;
                            order.swapMode = OrderLib.SWAPMODE_EXACTIN;
                            order.partiallyFillable = false;

                            // We can't set commissionInfos directly for hash since we precomputed ciHash
                            // Instead, compute manually
                            bytes32 structHash = keccak256(abi.encode(
                                OrderLib.TYPE_HASH,
                                address(order.fromTokenAddress),
                                address(order.toTokenAddress),
                                order.owner,
                                order.receiver,
                                order.fromTokenAmount,
                                order.toTokenAmount,
                                order.validTo,
                                order.appData,
                                order.swapMode,
                                order.partiallyFillable,
                                ciHash
                            ));
                            bytes32 digest = keccak256(abi.encodePacked(bytes2(0x1901), DOMAIN_SEP, structHash));

                            if (digest == EXPECTED) {
                                found++;
                                console2.log("*** MATCH FOUND! ***");
                                console2.log("  flag[0]:", flagOptions[f0] == FROM ? "FROM" : (flagOptions[f0] == (FROM|TOB) ? "FROM|TOB" : (flagOptions[f0] == TO ? "TO" : "TO|TOB")));
                                console2.log("  flag[1]:", flagOptions[f1] == FROM ? "FROM" : (flagOptions[f1] == (FROM|TOB) ? "FROM|TOB" : (flagOptions[f1] == TO ? "TO" : "TO|TOB")));
                                console2.log("  flag[2]:", flagOptions[f2] == FROM ? "FROM" : (flagOptions[f2] == (FROM|TOB) ? "FROM|TOB" : (flagOptions[f2] == TO ? "TO" : "TO|TOB")));
                                console2.log("  receiver:", receivers[r]);
                                console2.log("  toAmount:", toAmts[t]);
                            }
                        }
                    }
                }
            }
        }

        if (found == 0) {
            console2.log("No match found with basic flag combinations.");
            console2.log("Trying permutations of commission order...");

            // Try all 6 permutations of the 3 commissions with flag=FROM for all
            _tryPermutations(ciTypeHash, feePercents, refs, FROM);
            _tryPermutations(ciTypeHash, feePercents, refs, FROM | TOB);
        }
    }

    function _tryPermutations(
        bytes32 ciTypeHash,
        uint256[3] memory fp,
        address[3] memory refs,
        uint256 flag
    ) internal pure {
        // 6 permutations of 3 elements
        uint8[3][6] memory perms = [
            [0,1,2], [0,2,1], [1,0,2], [1,2,0], [2,0,1], [2,1,0]
        ];

        for (uint256 p = 0; p < 6; p++) {
            bytes32[] memory hashes = new bytes32[](3);
            for (uint256 i = 0; i < 3; i++) {
                uint8 idx = perms[p][i];
                hashes[i] = keccak256(abi.encode(ciTypeHash, fp[idx], refs[idx], flag));
            }
            bytes32 ciHash = keccak256(abi.encodePacked(hashes));

            // Test with receiver=0, toAmt=2093157
            bytes32 structHash = keccak256(abi.encode(
                OrderLib.TYPE_HASH,
                address(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2),
                address(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48),
                address(0xd83be9ABa0C6A872056fa6871df59E4Ed1485D62),
                address(0),
                uint256(1000000000000000),
                uint256(2093157),
                uint32(1774258453),
                bytes32(0xb44dd4943b8f671e3e555b6e0fb8a882fd4c81d2bf2fbe27bf2bc76794d6f1ce),
                OrderLib.SWAPMODE_EXACTIN,
                false,
                ciHash
            ));
            bytes32 digest = keccak256(abi.encodePacked(bytes2(0x1901), DOMAIN_SEP, structHash));

            if (digest == EXPECTED) {
                console2.log("*** MATCH: permutation ***");
                console2.log("  order:", perms[p][0], perms[p][1], perms[p][2]);
                console2.log("  flag:", flag == FROM ? "FROM" : "FROM|TOB");
            }
        }
    }
}
