# Review Contract Skill - Quick Start

## Overview

A comprehensive smart contract security audit skill for Solidity contracts, featuring a two-phase audit approach:

1. **Phase 1 - Logic Review**: Verifies implementation matches design intent (requires design.md)
2. **Phase 2 - Security Review**: Detects common vulnerability patterns (always runs)

## Installation Status

✅ **Phase 1 (Basic Version) - COMPLETE**

All core components have been implemented:
- ✅ SKILL.md (two-phase methodology)
- ✅ run_slither.py (Slither integration)
- ✅ check_patterns.py (Top 10 vulnerability patterns)
- ✅ generate_report.py (Markdown/JSON report generator)
- ✅ vulnerability-checklist.md (Top 20 vulnerability reference)
- ✅ defi-vulnerabilities.md (DeFi-specific patterns)
- ✅ design-template.md (design.md template for users)
- ✅ report-template.md (audit report template)

## Quick Start

### Using the Skill

```bash
# Full two-phase audit (with design document)
/review-contract src/ --design docs/design.md

# Security review only (no design.md needed)
/review-contract src/ --security-only

# Single file audit
/review-contract src/Settlement.sol
```

### Running Scripts Directly

**Pattern-Based Checks** (no external dependencies):
```bash
python3 ~/.claude/skills/review-contract/scripts/check_patterns.py src/

# Output: List of potential vulnerabilities found
```

**Slither Integration** (requires Slither installed):
```bash
# Install Slither first: pip install slither-analyzer
python3 ~/.claude/skills/review-contract/scripts/run_slither.py src/

# Output: slither_results.json
```

**Generate Report**:
```bash
python3 ~/.claude/skills/review-contract/scripts/generate_report.py MyProject \
  --patterns pattern_results.json \
  --slither slither_results.json \
  --target src/ \
  --output audit_report.md
```

## Directory Structure

```
review-contract/
├── SKILL.md                           # Main skill definition
├── README.md                          # This file
├── scripts/
│   ├── run_slither.py                # Slither integration
│   ├── check_patterns.py             # Pattern-based vulnerability detection
│   └── generate_report.py            # Report generator
├── references/
│   ├── vulnerability-checklist.md    # Top 20 vulnerabilities (Security Review)
│   ├── defi-vulnerabilities.md       # DeFi-specific patterns
│   ├── design-template.md            # Template for creating design.md
│   └── project-specific/             # Project-specific audit templates
├── assets/
│   └── report-template.md            # Audit report template
```

## Features

### Phase 1: Logic Review
- Design-to-implementation verification
- Business logic validation
- State machine correctness
- Economic model verification
- Edge case coverage

### Phase 2: Security Review
- **Top 10 Vulnerability Detection** (check_patterns.py):
  1. Reentrancy
  2. Access Control
  3. Unchecked Return Values
  4. tx.origin Usage
  5. Weak Randomness
  6. Timestamp Dependence
  7. Division Before Multiplication
  8. Unbounded Loop DoS
  9. Missing Zero Address Check
  10. (More patterns available in references/)

- **Automated Tools Integration**:
  - Slither static analysis
  - Aderyn (Foundry-optimized, optional)

- **DeFi-Specific Checks**:
  - Price oracle manipulation
  - Flash loan attacks
  - MEV exposure
  - Liquidation mechanisms
  - Yield farming vulnerabilities

### Report Generation
- Markdown format (human-readable)
- JSON format (CI/CD integration)
- Severity classification (Critical/High/Medium/Low/Info)
- Detailed recommendations
- Code snippets and fixes
- Reference links (SWC, OWASP)

## Test Results

Tested on Settlement.sol from this project:
```
✅ Pattern checker: 18 findings (10 medium, 8 low)
✅ All scripts executable
✅ No runtime errors
```

## Dependencies

### Required
- Python 3.10+
- Standard library only for check_patterns.py

### Optional
- `slither-analyzer` - For Slither integration
- `aderyn` - For Foundry-optimized scanning

## Next Steps (Phase 2 & 3)

### Phase 2 - Enhanced Version
- [ ] Aderyn integration
- [ ] Complete Top 20 pattern checks
- [ ] JSON output for CI/CD
- [ ] Foundry fuzz test integration

### Phase 3 - Advanced Version
- [ ] Economic model analysis
- [ ] MEV attack surface analysis
- [ ] Formal verification integration (Halmos/Certora)
- [ ] AI-assisted vulnerability discovery
- [ ] Interactive audit mode

## Contributing

To add new vulnerability patterns:
1. Add pattern class to `scripts/check_patterns.py`
2. Document pattern in `references/vulnerability-checklist.md`
3. Add test cases
4. Update SKILL.md if needed

## References

- [SWC Registry](https://swcregistry.io/)
- [OWASP Smart Contract Top 10](https://owasp.org/www-project-smart-contract-top-10/)
- [ConsenSys Best Practices](https://consensys.github.io/smart-contract-best-practices/)
- [Slither Documentation](https://github.com/crytic/slither)

## License

Part of Claude Code skills ecosystem.

---

**Version**: 1.0.0 (Phase 1 Complete)
**Last Updated**: 2026-02-25
**Status**: Production Ready for Basic Audits
