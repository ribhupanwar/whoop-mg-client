# V26 — actual V25 caller census and indirect-dispatch evidence

Owner executed V25 on the local pinned WHOOP 5.83.0 IPA. The complete 1,230-byte ipa-motion-callers-v25.log was retrieved via STRAP-PC. Report window SHA256 44fa57fa18b6612937928c6f7f869ce93e0c24b605aef607f99e6318b5651a61. It reports executable SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e and 671,160 function starts, consistent with the earlier independent linker index. This is a verified owner-run report, not another full binary scan in this environment.

## Direct census outcome

Six V25 exact seed entries were searched. Only 0x106ac03bc had a hit: B at 0x106ac0ef0, linker span [0x106ac0ef0,0x106ac0ef4). The five other seeds had zero direct hits. The second level found zero direct references to the one-instruction branch thunk; no frontier remained and no frontier targets were omitted. This excludes neither indirect calls nor inlined paths. The expected direct-search dead end is now measured on the actual IPA.

## Live read-only Ghidra cross-reference follow-up

Existing hash-pinned Ghidra job 95754227e5b446b58961e3202f3594c1, read-only. The new queries recovered these data references, aligned with the saved Swift conformance report:

| Slot address | Referenced address | Evidence |
|---|---|---|
| 0x10b892cd0 | 0x109c078c0 | ActivityClassifierCoreML conformance (retained metadata) |
| 0x10b892cd8 | 0x1005339cc | code pointer, semantic unknown |
| 0x10b892ce0 | 0x106ac0ef0 | pointer to the branch thunk from actual V25 scan |
| 0x10b892ce8 | 0x106ac0ef4 | adjacent code pointer, semantic unknown |
| 0x10b892cf0 | 0x10aa27504 | protocol descriptor reference |
| 0x10b892cf8 | 0x109c079b8 | RepDetectorCoreML conformance (retained metadata) |
| 0x10b892d00 | 0x1000ed014 | indexed routine returns integer 11 |
| 0x10b892d08 | 0x1017c7058 | code pointer, semantic unknown |
| 0x10b892d10 | 0x10aa275b8 | protocol descriptor reference |

Conformance 0x109c078c0 references the protocol slot 0x10b892cf0; conformance 0x109c079b8 references 0x10b892d10. These references support the Swift witness-table/indirect-dispatch interpretation. The integer 11 return is consistent with the known rep input width but cannot be assigned to a named protocol requirement without decoding that requirement. The complete runtime invocation is not proven.

The retained ipa-activity-deep-batch.log contains adjacent ADRP/ADD candidates at 0x106a4268c and 0x106a42974 for the two table bases. Both fall within the same linker function-start span [0x106a423f8,0x106a42a18), whose retained bounded branch census lists 16 BL candidates, including 0x106a426a0 -> 0x106a45734 and 0x106a4299c -> 0x106a5aba4. This is a focused common upstream setup/dispatch candidate, not proof of preprocessing or a call to a particular witness. Live Ghidra returns no indexed function for the common span and the inspected nearby callees (0x106a45734, 0x106a5aba4, 0x106a73c20); the direct xref index does not capture these retained ADRP/ADD pairs. No project reconstruction attempted.

## Integration decision

The 9/11 channel ordering, units, orientation, sampling cadence, feature construction and final repetition event aggregation are still unresolved. Do not manufacture missing channels or infer their meaning from widths. General automatic sport detection remains a separate unresolved path. Next evidence gate is read-only reconstruction of the specific common upstream function and protocol requirements in an authorized local analysis workspace, not another broad direct B/BL scan. No proprietary weights or code exported, no BLE writes, no physiological or production changes. This commit records original-IPA evidence only; no new classification accuracy result or production implementation is claimed.
