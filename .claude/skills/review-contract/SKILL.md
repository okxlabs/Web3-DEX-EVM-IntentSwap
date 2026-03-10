---
name: review-contract
description: Two-phase smart contract security auditing system for Solidity contracts. Phase 1 (Logic Review) requires design.md to verify implementation matches intended behavior and prevent logic bugs. Phase 2 (Security Review) uses a shared vulnerability ruleset to detect common attack vectors and prevent fund loss. Use when Claude needs to audit smart contracts, identify vulnerabilities, or generate security reports.
---

# Smart Contract Security Audit Skill

## Overview

This skill provides a two-phase audit approach:

1. **Logic Review** (逻辑审计) - Requires `design.md`
   - Goal: Verify implementation matches design intent
   - Prevents: Business logic bugs, state inconsistencies, economic exploits
   - Requires: Project-specific design documentation

2. **Security Review** (安全审计) - No additional docs needed
   - Goal: Detect common vulnerability patterns
   - Prevents: Fund loss from known attack vectors
   - Uses: Shared vulnerability ruleset + automated tools

---

## Quick Start

### Two-Phase Audit (Recommended)
```bash
# Full audit with both phases
/review-contract src/ --design docs/design.md

# Will perform:
# 1. Logic Review (against design.md)
# 2. Security Review (using vulnerability ruleset)
```

### Security Review Only
```bash
# Only check for common vulnerabilities
/review-contract src/ --security-only

# Useful for:
# - Quick security checks
# - CI/CD integration
# - Reviewing external contracts without design docs
```

### Logic Review Only
```bash
# Only verify logic against design
/review-contract src/ --logic-only --design docs/design.md

# Useful for:
# - Internal code reviews
# - Verifying refactors match original design
# - Pre-security audit validation
```

---

## Phase 1: Logic Review (逻辑审计)

### Why Logic Review Needs design.md

Logic bugs are **project-specific**. Without understanding the intended behavior, we cannot judge if the code is correct. Examples:

- ❌ Without design.md: "This function transfers tokens" - Is this correct? Who knows?
- ✅ With design.md: "Design says only owner can transfer" - Now we can verify access control!

### design.md Format

Create a `design.md` (or similar) with:

```markdown
# Contract Design Document

## 1. Overview
- Purpose: What does this contract do?
- Key actors: Who interacts with it?
- Trust assumptions: What do we trust/not trust?

## 2. State Machine
- States: What states can the system be in?
- Transitions: How do states change?
- Invariants: What must always be true?

## 3. Core Functions
For each important function:
- Purpose: What should it do?
- Preconditions: What must be true before calling?
- Postconditions: What must be true after calling?
- Access control: Who can call it?

## 4. Economic Model (if applicable)
- Fee structure: How are fees calculated?
- Incentives: What incentivizes good behavior?
- Attack costs: How much does an attack cost?

## 5. Edge Cases
- Zero values, max values, empty arrays
- Reentrancy scenarios
- Failure modes

## Example for Settlement.sol:
- settle() must be atomic (all-or-nothing)
- _computeXxx() must have no side effects except filledAmount
- Interactions must follow: pre-swap → swap → post-swap order
- Commission fees capped at 3%, surplus at 50%
- etc.
```

### Logic Review Process

When user provides design.md:

1. **Read design.md thoroughly**
   - Understand intended behavior
   - Note invariants and assumptions
   - Identify critical functions

2. **Map design to implementation**
   - For each design requirement, find corresponding code
   - Check if implementation matches design
   - Flag discrepancies

3. **Check state consistency**
   - Verify state machine transitions
   - Check invariants are maintained
   - Validate atomicity guarantees

4. **Verify economic model**
   - Check fee calculations match design
   - Verify caps and limits are enforced
   - Analyze incentive alignment

5. **Edge case validation**
   - Test boundary conditions mentioned in design
   - Check failure modes are handled
   - Verify recovery mechanisms

6. **Data flow integrity check**
   - Verify reference-type fields in loop-populated structs are deep-copied
   - Check all struct fields are read after construction
   - Verify assembly memory copy bounds are correct

7. **Composability check**
   - Verify assumptions about external contract behavior
   - Check callback/hook handling from token standards
   - Validate flash loan resistance for state-dependent logic

8. **Liveness check**
   - Verify every reachable state has a valid exit path
   - Check batch operations handle individual failures gracefully
   - Validate governance parameters allow future updates

9. **Generate logic review report**
   - Discrepancies between design and implementation
   - Missing edge case handling
   - State consistency issues
   - Economic model concerns

### Logic Review Checklist

Use this checklist when performing manual logic review:

- [ ] All functions in design.md are implemented
- [ ] No extra functions that contradict design intent
- [ ] State transitions match design state machine
- [ ] Invariants are enforced in code
- [ ] Access control matches design specifications
- [ ] Economic parameters (fees, caps) match design
- [ ] Edge cases from design.md are handled
- [ ] Atomicity guarantees are implemented correctly
- [ ] Recovery mechanisms exist for failure modes
- [ ] Reference-type fields in loop-populated structs are deep-copied
- [ ] All struct fields are read after construction
- [ ] Assembly memory copies use correct word-count bounds
- [ ] External contract behavior assumptions are documented and validated
- [ ] No reachable state permanently locks funds or blocks progress
- [ ] abi.encodePacked not used with multiple dynamic types for hashing
- [ ] Contract compiles and behaves correctly on target chain/EVM version

---

## Phase 2: Security Review (安全审计)

### Why Security Review Doesn't Need design.md

Security vulnerabilities are **universal patterns** that apply to all Solidity contracts:
- Reentrancy attack exists regardless of design intent
- Integer overflow is a bug regardless of what you're trying to build
- Missing access control is always wrong

These can be detected using a **shared vulnerability ruleset** that applies to all contracts.

### Security Review Process

1. **Automated scanning** (if tools available)
   ```bash
   python scripts/run_slither.py <target>
   # Optional: aderyn (not included, install separately if needed)
   ```

2. **Pattern-based checks**
   ```bash
   python scripts/check_patterns.py <target>
   ```
   Checks Top 30 vulnerability patterns from the shared ruleset

3. **Manual verification**
   - Apply checklist from `references/vulnerability-checklist.md`
   - Each vulnerability has detection rules and examples
   - No design knowledge needed

4. **Exploitability verification** (for each finding rated MEDIUM or above)
   - Trace the complete execution path from entry point to stated impact
   - Check if existing guards (reentrancy guard, revert pattern, access control) block the path
   - Verify the stated impact is actually achievable given the contract's constraints
   - Downgrade or dismiss findings where mitigations fully neutralize the attack path

5. **Generate security report**
   - Critical/High/Medium/Low/Info severity
   - Each finding includes: location, description, impact, fix
   - References to SWC/OWASP standards

### Shared Vulnerability Ruleset

The ruleset is maintained in `references/vulnerability-checklist.md` and covers:

#### Top 30 Universal Vulnerabilities

1. **Reentrancy** - CEI pattern violations, external call risks
2. **Access Control** - Missing modifiers, tx.origin usage
3. **Integer Safety** - Overflow/underflow, division by zero
4. **Unchecked Returns** - Ignored return values from calls
5. **Token Operations** - Unsafe transfers, approve race condition
6. **Delegatecall** - To untrusted contracts
7. **Randomness** - Weak random sources
8. **Signature Validation** - Missing nonce, chainId, deadline
9. **Time Manipulation** - block.timestamp dependencies
10. **DoS Patterns** - Unbounded loops, external call DoS
11. **Front-running** - MEV exposure, missing slippage protection
12. **Price Manipulation** - Oracle dependencies, flash loan attacks
13. **Uninitialized Storage** - Storage pointer bugs
14. **Shadowing** - State variable shadowing
15. **Constructor Issues** - Wrong constructor name
16. **Selfdestruct** - Unprotected selfdestruct
17. **Forced Ether** - Force-sending ether issues
18. **Short Address** - Short address attack
19. **Block Gas Limit** - Operations that might exceed gas limit
20. **Deprecated Features** - Using deprecated Solidity features
21. **Memory Reference Aliasing** - Reference-type pointer copy in loops
22. **Unsafe Assembly Memory Ops** - Incorrect word-count in memory copy
23. **Dead Struct Fields** - Fields written but never read
24. **Compiler/EVM Compatibility** - solc version bugs, chain-specific behavior
25. **Composability Risks** - External dependency assumptions, callback re-entry
26. **Liveness/Deadlock** - Permanently stuck states, locked funds
27. **Encoding Collisions** - abi.encodePacked hash ambiguity
28. **Transient Storage Leakage** - EIP-1153 tstore/tload state persists across consecutive calls in same transaction
29. **Dead Code from Exclusive Conditions** - require/assert guards that can never trigger due to logically exclusive upstream assignments
30. **Assembly Free Memory Pointer** - Writing past free memory pointer without updating mstore(0x40) when data is referenced later

Each rule includes:
- Detection pattern (AST/regex)
- Code examples (vulnerable vs secure)
- Fix recommendations
- References (SWC-XXX, OWASP)

---

## Workflow

### Full Two-Phase Audit

```
User: /review-contract src/ --design docs/design.md

Claude:
1. ✓ Found design.md - will perform Logic Review
2. ✓ Will also perform Security Review (always included)

Starting Phase 1: Logic Review
- Reading design.md...
- Mapping design requirements to code...
- Checking Settlement.sol against design...
  ✓ settle() function matches 8-step flow in design
  ✗ Design says commission cap is 3%, but code has 5% [MISMATCH]
  ✓ _computeXxx() functions have no side effects (except filledAmount)
  ✗ Design requires deadline check, but missing in code [MISSING]

Logic Review: 2 issues found

Starting Phase 2: Security Review
- Running automated tools...
- Checking vulnerability patterns...
  [Critical] Reentrancy risk in settle() at line 123
  [High] Missing zero address check in constructor
  [Medium] Timestamp dependence in timeout logic

Security Review: 3 issues found

Generating combined report...
```

### Security Review Only

```
User: /review-contract src/ --security-only

Claude:
Performing Security Review (no design.md provided)...
- Running Slither...
- Checking Top 27 vulnerability patterns...
[Lists security findings]

Note: Logic Review skipped. To verify business logic,
provide design.md and remove --security-only flag.
```

---

## Available Scripts

### Phase 1: Logic Review Process

Logic Review is **performed manually by Claude** rather than via automated scripts:

- **Why manual?** Logic verification requires semantic understanding of design intent, context-aware analysis, and flexible reasoning that cannot be captured in simple pattern matching
- **Process**: Claude reads design.md, analyzes contract implementation, and identifies discrepancies between intended and actual behavior
- **Reference**: Follow the 9-step Logic Review Process described in the Phase 1 section above

### Phase 2: Security Review Scripts

- **`scripts/run_slither.py <target>`** - Automated static analysis (requires Slither)
- **`scripts/check_patterns.py <target>`** - Pattern-based vulnerability detection (no dependencies)
- **`scripts/generate_report.py`** - Generate Markdown/JSON reports

**Note**: Aderyn integration is not included but can be added if needed (external tool).

---

## Reference Files

### Logic Review References

- **`references/design-template.md`** - Template for creating design.md
- **Logic Review Checklist** - See checklist in Phase 1 section above
- **Project-specific examples** - Can be added to `references/project-specific/` as needed

### Security Review References

- **`references/vulnerability-checklist.md`** - Top 27 vulnerability ruleset
  - Each vulnerability fully documented
  - Detection patterns
  - Code examples
  - Fixes and references

- **`references/defi-vulnerabilities.md`** - DeFi-specific patterns
  - Oracle manipulation
  - Flash loan attacks
  - MEV protection
  - Liquidation issues

---

## Report Structure

### Combined Report (Both Phases)

```markdown
# Security Audit Report

## Executive Summary
- Contracts audited: X files, Y lines of code
- Phase 1 (Logic): Z issues found
- Phase 2 (Security): W issues found
- Overall risk: [High/Medium/Low]

## Phase 1: Logic Review Findings

### [Critical] Design Mismatch: Commission Cap
Location: src/FeeLib.sol:45
Design Says: Commission capped at 3%
Implementation: Caps at 5%
Impact: Higher fees than intended, trust violation
Recommendation: Change MAX_COMMISSION to 3%

[More logic findings...]

## Phase 2: Security Review Findings

### [Critical] Reentrancy Risk
Location: src/Settlement.sol:123
Pattern: State update after external call
Impact: Attacker can drain funds
Recommendation: Apply CEI pattern or ReentrancyGuard
Reference: SWC-107

[More security findings...]

## Recommendations
1. Fix design mismatches immediately
2. Address all Critical/High security issues before deployment
3. Consider formal verification for settle() function

## Appendix
- Tool versions
- Audit date
- Vulnerability references
```

---

## Best Practices

### For Logic Review
1. **Write design.md early** - Ideally before implementation
2. **Keep it updated** - Update design when code changes
3. **Be specific** - Vague designs lead to vague reviews
4. **Include invariants** - "What must always be true?"
5. **Document assumptions** - "We assume X is trusted"

### For Security Review
1. **Don't skip it** - Even if logic is perfect, security bugs exist
2. **Update the ruleset** - Add new vulnerabilities as discovered
3. **Share findings** - Contribute back to the community ruleset
4. **Automate** - Run security review in CI/CD
5. **Stay current** - Follow new attack vectors

### For Both
1. **Do both phases** - They catch different bugs
2. **Fix high-severity first** - Prioritize by impact
3. **Re-audit after fixes** - Fixes can introduce new bugs
4. **Document exceptions** - If you deliberately violate a rule, explain why

---

## Examples

### Example 1: Full Audit with Design

```
User: I want to audit Settlement.sol. Here's the design doc:
[Provides design.md content]

/review-contract src/Settlement.sol --design design.md

Claude:
Thank you for providing the design document. I'll perform both phases:

Phase 1: Logic Review
- Verifying settle() implements the 8-step flow...
- Checking fee cap enforcement...
- Validating atomicity guarantees...
[Detailed logic findings]

Phase 2: Security Review
- Scanning for reentrancy...
- Checking access controls...
- Validating token operations...
[Detailed security findings]

Would you like me to generate a full report?
```

### Example 2: Security-Only Quick Check

```
User: /review-contract src/ --security-only

Claude:
Running Security Review (no logic review)...

[5 minutes later]
Found 8 issues:
- 1 Critical: Reentrancy in settle()
- 2 High: Missing access controls
- 3 Medium: Timestamp dependencies
- 2 Low: Code quality issues

Critical issue details:
[Shows critical finding with fix]

Should I generate a full security report?
```

---

## Maintaining the Ruleset

The vulnerability ruleset in `references/vulnerability-checklist.md` should be:

1. **Community-maintained** - Anyone can contribute
2. **Version-controlled** - Track changes over time
3. **Evidence-based** - Each rule backed by real exploits
4. **Living document** - Updated as new vulnerabilities emerge

Contributing a new rule:
1. Document the vulnerability pattern
2. Provide detection logic
3. Include exploit example
4. Show secure alternative
5. Reference standards (SWC/OWASP)
6. Submit PR or update directly

---

## Notes

- Phase 1 (Logic Review) is only as good as the design.md quality
- Phase 2 (Security Review) cannot catch logic bugs, only pattern bugs
- Best results: Do both phases
- Minimum requirement: Always do Phase 2 (security) before deployment
- Recommended: Do Phase 1 (logic) for all critical contracts

---

**Skill Version**: 2.0.0 (Two-Phase Design)
**Last Updated**: 2026-02-25
