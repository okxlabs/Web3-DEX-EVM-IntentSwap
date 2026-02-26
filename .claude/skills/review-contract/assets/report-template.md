# Security Audit Report

**Project**: {{PROJECT_NAME}}
**Target**: {{TARGET_PATH}}
**Audit Date**: {{AUDIT_DATE}}
**Auditor**: Claude Code review-contract skill
**Report Version**: 1.0

---

## Executive Summary

### Overview
This security audit was conducted on {{PROJECT_NAME}} to identify potential vulnerabilities, code quality issues, and areas for improvement.

### Scope
- **Files Audited**: {{FILE_COUNT}} Solidity files
- **Lines of Code**: {{LOC}} lines
- **Audit Type**: {{AUDIT_TYPE}} <!-- Full (Logic + Security) or Security Only -->

### Key Findings
- **Total Issues**: {{TOTAL_ISSUES}}
- **Critical**: {{CRITICAL_COUNT}}
- **High**: {{HIGH_COUNT}}
- **Medium**: {{MEDIUM_COUNT}}
- **Low**: {{LOW_COUNT}}
- **Informational**: {{INFO_COUNT}}

### Overall Risk Assessment
{{RISK_LEVEL}}

{{RISK_DESCRIPTION}}

---

## Phase 1: Logic Review Findings

<!-- Only included if design.md was provided -->

### Summary
The logic review verifies that the implementation matches the design intent specified in `design.md`.

**Total Logic Issues Found**: {{LOGIC_ISSUES_COUNT}}

---

### [CRITICAL] {{TITLE}}

**Location**: `{{FILE}}:{{LINE}}`

**Design Specification**:
{{DESIGN_SPEC}}

**Actual Implementation**:
{{ACTUAL_IMPL}}

**Impact**:
{{IMPACT_DESCRIPTION}}

**Recommendation**:
{{RECOMMENDATION}}

---

## Phase 2: Security Review Findings

### Summary
The security review checks for common vulnerability patterns using automated tools and manual analysis.

**Tools Used**:
- Slither Static Analysis
- Pattern-Based Vulnerability Detection
- Manual Code Review

---

### CRITICAL Severity Issues

#### 1. {{VULNERABILITY_TITLE}}

**Location**: `{{FILE}}:{{LINE}}`

**Detected by**: {{SOURCE}}

**Category**: {{CATEGORY}}

**Description**:
{{DESCRIPTION}}

**Vulnerable Code**:
```solidity
{{CODE_SNIPPET}}
```

**Impact**:
{{IMPACT}}

**Proof of Concept**:
```solidity
// PoC showing exploitation
{{POC_CODE}}
```

**Recommendation**:
```solidity
// Secure implementation
{{FIXED_CODE}}
```

**References**:
- {{REFERENCE_1}}
- {{REFERENCE_2}}

**Confidence**: {{CONFIDENCE}}

---

### HIGH Severity Issues

#### 2. {{VULNERABILITY_TITLE}}

[Same format as Critical]

---

### MEDIUM Severity Issues

#### 3. {{VULNERABILITY_TITLE}}

[Same format as Critical]

---

### LOW Severity Issues

#### 4. {{VULNERABILITY_TITLE}}

[Same format as Critical]

---

### INFORMATIONAL Issues

#### 5. {{ISSUE_TITLE}}

[Same format but focused on best practices and code quality]

---

## Summary by Category

### Access Control ({{COUNT}})
- Critical: {{CRITICAL}}
- High: {{HIGH}}
- Medium: {{MEDIUM}}
- Low: {{LOW}}

### Reentrancy ({{COUNT}})
- Critical: {{CRITICAL}}
- High: {{HIGH}}
- Medium: {{MEDIUM}}
- Low: {{LOW}}

### Integer Safety ({{COUNT}})
- Critical: {{CRITICAL}}
- High: {{HIGH}}
- Medium: {{MEDIUM}}
- Low: {{LOW}}

[Continue for each category...]

---

## Detailed Recommendations

### Immediate Actions (Critical & High)

1. **[Critical] {{ISSUE_TITLE}}**
   - Fix: {{FIX_DESCRIPTION}}
   - Priority: Immediate
   - Impact: Fund loss prevention

2. **[High] {{ISSUE_TITLE}}**
   - Fix: {{FIX_DESCRIPTION}}
   - Priority: Before deployment
   - Impact: Security enhancement

### Short-term Actions (Medium)

1. **[Medium] {{ISSUE_TITLE}}**
   - Fix: {{FIX_DESCRIPTION}}
   - Priority: Next sprint
   - Impact: Functionality improvement

### Long-term Actions (Low & Informational)

1. **[Low] {{ISSUE_TITLE}}**
   - Fix: {{FIX_DESCRIPTION}}
   - Priority: Maintenance
   - Impact: Code quality

---

## Gas Optimization Opportunities

### High Impact (>10% savings)

1. **{{OPTIMIZATION_TITLE}}**
   - Location: `{{FILE}}:{{LINE}}`
   - Current: {{CURRENT_GAS}} gas
   - Optimized: {{OPTIMIZED_GAS}} gas
   - Savings: {{SAVINGS}}%
   - Implementation: {{DESCRIPTION}}

### Medium Impact (5-10% savings)

[Continue...]

### Low Impact (<5% savings)

[Continue...]

---

## Code Quality Assessment

### Strengths
- {{STRENGTH_1}}
- {{STRENGTH_2}}
- {{STRENGTH_3}}

### Areas for Improvement
- {{IMPROVEMENT_1}}
- {{IMPROVEMENT_2}}
- {{IMPROVEMENT_3}}

### Best Practices Compliance
- ✅ Uses Solidity 0.8.0+ (overflow protection)
- ✅ Follows CEI pattern
- ✅ Has access control on critical functions
- ⚠️ Missing natspec documentation
- ⚠️ Test coverage could be improved

---

## Testing Recommendations

### Unit Tests Needed
- [ ] Test signature verification with invalid signatures
- [ ] Test fee calculations at boundary values
- [ ] Test access control on all protected functions
- [ ] Test overflow scenarios

### Integration Tests Needed
- [ ] Test with fee-on-transfer tokens
- [ ] Test with ERC777 callback tokens
- [ ] Test reentrancy scenarios
- [ ] Test multi-contract interactions

### Fuzzing Tests Needed
- [ ] Fuzz order parameters
- [ ] Fuzz fee calculations
- [ ] Fuzz token amounts
- [ ] Fuzz interaction sequences

---

## Audit Methodology

### Automated Analysis
1. **Slither Static Analysis**
   - Version: {{SLITHER_VERSION}}
   - Detectors run: {{DETECTOR_COUNT}}
   - Findings: {{SLITHER_FINDINGS}}

2. **Pattern-Based Detection**
   - Patterns checked: {{PATTERN_COUNT}}
   - Findings: {{PATTERN_FINDINGS}}

### Manual Review
1. **Code Review**
   - Line-by-line review of critical functions
   - State machine analysis
   - External call tracing
   - Access control verification

2. **Logic Verification** (if design.md provided)
   - Design-to-implementation mapping
   - Invariant verification
   - Economic model validation

3. **DeFi-Specific Checks**
   - Price manipulation risks
   - Flash loan attack vectors
   - MEV exposure
   - Liquidation mechanism review

---

## Standards Compliance

### Checked Against
- ✅ OWASP Smart Contract Top 10
- ✅ Smart Contract Weakness Classification (SWC)
- ✅ ConsenSys Best Practices
- ✅ Trail of Bits Recommendations

### EIP/ERC Compliance
- ✅ EIP-712: Typed structured data hashing and signing
- ✅ EIP-1271: Standard signature validation method for contracts
- ✅ ERC-20: Token standard compliance
- [ ] ERC-165: Standard interface detection (if applicable)

---

## Risk Matrix

| Risk Level | Likelihood | Impact | Examples |
|------------|------------|--------|----------|
| Critical   | High       | High   | {{EXAMPLE}} |
| High       | Medium     | High   | {{EXAMPLE}} |
| Medium     | Medium     | Medium | {{EXAMPLE}} |
| Low        | Low        | Low    | {{EXAMPLE}} |
| Info       | N/A        | N/A    | {{EXAMPLE}} |

---

## Appendix A: Files Audited

1. `{{FILE_1}}` - {{LOC}} lines
2. `{{FILE_2}}` - {{LOC}} lines
3. `{{FILE_3}}` - {{LOC}} lines

Total: {{TOTAL_FILES}} files, {{TOTAL_LOC}} lines

---

## Appendix B: Tools and Versions

- **Slither**: {{VERSION}}
- **Solidity**: {{VERSION}}
- **Foundry**: {{VERSION}} (if applicable)
- **Python**: {{VERSION}}

---

## Appendix C: Vulnerability References

### SWC Registry
- SWC-107: Reentrancy - https://swcregistry.io/docs/SWC-107
- SWC-105: Unprotected Ether Withdrawal - https://swcregistry.io/docs/SWC-105
- [Continue...]

### Additional Resources
- ConsenSys Best Practices: https://consensys.github.io/smart-contract-best-practices/
- OWASP Top 10: https://owasp.org/www-project-smart-contract-top-10/
- DeFi Security Summit: https://defisecuritysummit.org/

---

## Appendix D: Auditor Notes

### Assumptions Made
- {{ASSUMPTION_1}}
- {{ASSUMPTION_2}}

### Out of Scope
- {{OUT_OF_SCOPE_1}}
- {{OUT_OF_SCOPE_2}}

### Limitations
- {{LIMITATION_1}}
- {{LIMITATION_2}}

---

## Disclaimer

This security audit report represents a point-in-time assessment of the smart contract code reviewed. The audit:

- **Does not guarantee** the absence of vulnerabilities
- **Does not guarantee** the security of the protocol under all conditions
- **Is limited** to the code provided at the time of audit
- **Does not cover** off-chain components, front-ends, or operational security

### Responsibilities

The development team is responsible for:
- Implementing recommended fixes
- Re-auditing after significant changes
- Maintaining security practices
- Monitoring deployed contracts
- Responding to incidents

### Liability

The auditors are not liable for:
- Undiscovered vulnerabilities
- Losses or damages arising from use of audited code
- Changes made after audit
- External factors (oracle failures, network issues, etc.)

---

## Follow-up Actions

### Immediate (Before Deployment)
- [ ] Fix all Critical findings
- [ ] Fix all High findings
- [ ] Verify fixes with unit tests
- [ ] Re-run automated tools

### Short-term (First Week)
- [ ] Fix Medium findings
- [ ] Improve test coverage
- [ ] Update documentation
- [ ] Set up monitoring

### Long-term (First Month)
- [ ] Fix Low findings
- [ ] Implement gas optimizations
- [ ] Consider formal verification
- [ ] Plan bug bounty program

---

## Contact and Support

For questions or clarifications about this report:
- Review the SKILL.md documentation
- Check references for vulnerability details
- Re-run audit with updated code

---

**End of Report**

**Report Generated**: {{TIMESTAMP}}
**Generated by**: Claude Code review-contract skill v{{VERSION}}
