#!/usr/bin/env python3
"""
Pattern-Based Vulnerability Checker

Implements AST-based pattern matching to detect Top 10 vulnerability patterns
in Solidity contracts. This is part of Phase 2 (Security Review).
"""

import re
import sys
from pathlib import Path
from typing import List, Dict, Set, Tuple
from dataclasses import dataclass, field
from enum import Enum


class Severity(Enum):
    """Finding severity levels"""
    CRITICAL = "critical"
    HIGH = "high"
    MEDIUM = "medium"
    LOW = "low"
    INFORMATIONAL = "informational"


@dataclass
class CodeLocation:
    """Represents a location in source code"""
    file: str
    line: int
    code_snippet: str = ""

    def __str__(self):
        return f"{self.file}:{self.line}"


@dataclass
class PatternFinding:
    """Represents a vulnerability found by pattern matching"""
    severity: Severity
    category: str
    title: str
    description: str
    location: CodeLocation
    recommendation: str
    references: List[str] = field(default_factory=list)
    confidence: str = "medium"

    def to_dict(self) -> Dict:
        return {
            "severity": self.severity.value,
            "category": self.category,
            "title": self.title,
            "description": self.description,
            "location": str(self.location),
            "file": self.location.file,
            "line": self.location.line,
            "code_snippet": self.location.code_snippet,
            "recommendation": self.recommendation,
            "references": self.references,
            "confidence": self.confidence
        }


class VulnerabilityPattern:
    """Base class for vulnerability pattern checkers"""

    name: str = "Unknown"
    severity: Severity = Severity.MEDIUM
    description: str = ""
    recommendation: str = ""
    references: List[str] = []

    def check(self, file_path: Path, content: str) -> List[PatternFinding]:
        """Check for this pattern in the given file"""
        raise NotImplementedError


class ReentrancyPattern(VulnerabilityPattern):
    """Detect potential reentrancy vulnerabilities"""

    name = "Reentrancy"
    severity = Severity.CRITICAL
    description = "State changes after external calls (CEI pattern violation)"
    recommendation = "Follow Checks-Effects-Interactions pattern: update state before external calls, or use ReentrancyGuard"
    references = ["SWC-107", "https://consensys.github.io/smart-contract-best-practices/attacks/reentrancy/"]

    # Patterns for external calls
    EXTERNAL_CALLS = [
        r'\.call\s*\{',
        r'\.transfer\s*\(',
        r'\.send\s*\(',
        r'\.delegatecall\s*\{',
    ]

    # Patterns for state changes
    STATE_CHANGES = [
        r'\w+\[.*\]\s*=',  # Array/mapping assignment
        r'\w+\s*=\s*',     # Variable assignment
        r'\w+\s*\+=',      # Increment
        r'\w+\s*-=',       # Decrement
    ]

    def check(self, file_path: Path, content: str) -> List[PatternFinding]:
        findings = []
        lines = content.split('\n')

        # Simple heuristic: look for external calls followed by state changes
        # within the same function
        in_function = False
        function_start = 0
        external_call_line = None

        for i, line in enumerate(lines, 1):
            # Track function boundaries
            if re.search(r'\bfunction\s+\w+', line):
                in_function = True
                function_start = i
                external_call_line = None
            elif in_function and line.strip().startswith('}'):
                in_function = False

            if not in_function:
                continue

            # Check for external calls
            for pattern in self.EXTERNAL_CALLS:
                if re.search(pattern, line):
                    external_call_line = i
                    break

            # If we've seen an external call, check for state changes after it
            if external_call_line and i > external_call_line:
                for pattern in self.STATE_CHANGES:
                    if re.search(pattern, line) and not line.strip().startswith('//'):
                        findings.append(PatternFinding(
                            severity=self.severity,
                            category=self.name,
                            title="Potential Reentrancy Vulnerability",
                            description=f"State change at line {i} after external call at line {external_call_line}. {self.description}",
                            location=CodeLocation(str(file_path), i, line.strip()),
                            recommendation=self.recommendation,
                            references=self.references,
                            confidence="medium"
                        ))
                        break

        return findings


class AccessControlPattern(VulnerabilityPattern):
    """Detect missing access control"""

    name = "Access Control"
    severity = Severity.HIGH
    description = "Function missing access control modifier"
    recommendation = "Add appropriate access control modifier (onlyOwner, onlyRole, etc.) to sensitive functions"
    references = ["SWC-105", "SWC-115"]

    # Sensitive function names that should have access control
    SENSITIVE_NAMES = [
        'withdraw', 'transfer', 'mint', 'burn', 'set', 'update',
        'change', 'pause', 'unpause', 'destroy', 'selfdestruct',
        'delegate', 'upgrade', 'initialize', 'execute'
    ]

    # Access control modifiers
    ACCESS_MODIFIERS = [
        'onlyOwner', 'onlyAdmin', 'onlyRole', 'onlyGovernance',
        'requiresAuth', 'authorized', 'whenNotPaused'
    ]

    def check(self, file_path: Path, content: str) -> List[PatternFinding]:
        findings = []
        lines = content.split('\n')

        for i, line in enumerate(lines, 1):
            # Match function declarations
            func_match = re.search(r'function\s+(\w+)\s*\([^)]*\)\s*(public|external)', line)
            if not func_match:
                continue

            func_name = func_match.group(1)
            visibility = func_match.group(2)

            # Check if function name suggests it should have access control
            is_sensitive = any(keyword in func_name.lower() for keyword in self.SENSITIVE_NAMES)

            if not is_sensitive:
                continue

            # Check next few lines for access modifiers
            has_modifier = False
            for j in range(i, min(i + 3, len(lines))):
                if any(mod in lines[j-1] for mod in self.ACCESS_MODIFIERS):
                    has_modifier = True
                    break

            if not has_modifier:
                findings.append(PatternFinding(
                    severity=self.severity,
                    category=self.name,
                    title=f"Missing Access Control on {func_name}()",
                    description=f"Function '{func_name}' is {visibility} but has no access control modifier. {self.description}",
                    location=CodeLocation(str(file_path), i, line.strip()),
                    recommendation=self.recommendation,
                    references=self.references,
                    confidence="medium"
                ))

        return findings


class UncheckedReturnPattern(VulnerabilityPattern):
    """Detect unchecked return values"""

    name = "Unchecked Return Values"
    severity = Severity.MEDIUM
    description = "Return value from external call not checked"
    recommendation = "Always check return values from .call(), .delegatecall(), and token operations. Use SafeERC20 for tokens."
    references = ["SWC-104"]

    CALL_PATTERNS = [
        (r'\.call\s*\{[^}]*\}\s*\([^)]*\)\s*;', 'call'),
        (r'\.delegatecall\s*\([^)]*\)\s*;', 'delegatecall'),
        (r'\.send\s*\([^)]*\)\s*;', 'send'),
    ]

    def check(self, file_path: Path, content: str) -> List[PatternFinding]:
        findings = []
        lines = content.split('\n')

        for i, line in enumerate(lines, 1):
            # Skip if return value is captured
            if re.search(r'\(.*\)\s*=\s*.*\.call', line):
                continue

            for pattern, call_type in self.CALL_PATTERNS:
                if re.search(pattern, line):
                    findings.append(PatternFinding(
                        severity=self.severity,
                        category=self.name,
                        title=f"Unchecked {call_type}() Return Value",
                        description=f"Return value from {call_type}() not checked. {self.description}",
                        location=CodeLocation(str(file_path), i, line.strip()),
                        recommendation=self.recommendation,
                        references=self.references,
                        confidence="high"
                    ))

        return findings


class TxOriginPattern(VulnerabilityPattern):
    """Detect tx.origin usage for authentication"""

    name = "tx.origin Usage"
    severity = Severity.MEDIUM
    description = "Using tx.origin for authentication (vulnerable to phishing)"
    recommendation = "Use msg.sender instead of tx.origin for authentication"
    references = ["SWC-115"]

    def check(self, file_path: Path, content: str) -> List[PatternFinding]:
        findings = []
        lines = content.split('\n')

        for i, line in enumerate(lines, 1):
            if 'tx.origin' in line and not line.strip().startswith('//'):
                # Check if it's used for authentication (require/if)
                if re.search(r'(require|if)\s*\([^)]*tx\.origin', line):
                    findings.append(PatternFinding(
                        severity=self.severity,
                        category=self.name,
                        title="tx.origin Used for Authentication",
                        description=self.description,
                        location=CodeLocation(str(file_path), i, line.strip()),
                        recommendation=self.recommendation,
                        references=self.references,
                        confidence="high"
                    ))

        return findings


class WeakRandomnessPattern(VulnerabilityPattern):
    """Detect weak randomness sources"""

    name = "Weak Randomness"
    severity = Severity.HIGH
    description = "Using predictable sources for randomness"
    recommendation = "Use Chainlink VRF or similar oracle for verifiable randomness"
    references = ["SWC-120"]

    WEAK_SOURCES = [
        'block.timestamp',
        'block.number',
        'blockhash',
        'block.difficulty',
        'now'  # Solidity < 0.7.0
    ]

    def check(self, file_path: Path, content: str) -> List[PatternFinding]:
        findings = []
        lines = content.split('\n')

        for i, line in enumerate(lines, 1):
            # Skip comments
            if line.strip().startswith('//'):
                continue

            # Check if line contains keccak256 with weak sources
            if 'keccak256' in line or 'sha256' in line:
                for weak_source in self.WEAK_SOURCES:
                    if weak_source in line:
                        findings.append(PatternFinding(
                            severity=self.severity,
                            category=self.name,
                            title=f"Weak Randomness Using {weak_source}",
                            description=f"Using {weak_source} as randomness source. {self.description}",
                            location=CodeLocation(str(file_path), i, line.strip()),
                            recommendation=self.recommendation,
                            references=self.references,
                            confidence="high"
                        ))
                        break

        return findings


class TimestampDependencePattern(VulnerabilityPattern):
    """Detect timestamp dependence"""

    name = "Timestamp Dependence"
    severity = Severity.LOW
    description = "Logic depends on block.timestamp (miner can manipulate ~15 seconds)"
    recommendation = "Use block.timestamp only for long durations (hours/days). For short timeouts, consider block.number."
    references = ["SWC-116"]

    def check(self, file_path: Path, content: str) -> List[PatternFinding]:
        findings = []
        lines = content.split('\n')

        for i, line in enumerate(lines, 1):
            if ('block.timestamp' in line or 'now' in line) and not line.strip().startswith('//'):
                # Check if used in critical logic (require, if, comparison)
                if re.search(r'(require|if|<=|>=|<|>)', line):
                    findings.append(PatternFinding(
                        severity=self.severity,
                        category=self.name,
                        title="Timestamp Dependence in Logic",
                        description=self.description,
                        location=CodeLocation(str(file_path), i, line.strip()),
                        recommendation=self.recommendation,
                        references=self.references,
                        confidence="low"
                    ))

        return findings


class DivisionBeforeMultiplicationPattern(VulnerabilityPattern):
    """Detect precision loss from division before multiplication"""

    name = "Precision Loss"
    severity = Severity.MEDIUM
    description = "Division before multiplication causes precision loss"
    recommendation = "Perform multiplication before division to preserve precision"
    references = ["Common Solidity Pitfalls"]

    def check(self, file_path: Path, content: str) -> List[PatternFinding]:
        findings = []
        lines = content.split('\n')

        for i, line in enumerate(lines, 1):
            # Look for pattern: var / num * num (division then multiplication)
            if re.search(r'\w+\s*/\s*\w+\s*\*\s*\w+', line) and not line.strip().startswith('//'):
                findings.append(PatternFinding(
                    severity=self.severity,
                    category=self.name,
                    title="Division Before Multiplication",
                    description=self.description,
                    location=CodeLocation(str(file_path), i, line.strip()),
                    recommendation=self.recommendation,
                    references=self.references,
                    confidence="medium"
                ))

        return findings


class UnboundedLoopPattern(VulnerabilityPattern):
    """Detect unbounded loops (potential DoS)"""

    name = "Unbounded Loop DoS"
    severity = Severity.MEDIUM
    description = "Loop over unbounded array (potential gas exhaustion)"
    recommendation = "Use pagination for large arrays, or switch to pull-over-push pattern"
    references = ["SWC-128"]

    def check(self, file_path: Path, content: str) -> List[PatternFinding]:
        findings = []
        lines = content.split('\n')

        for i, line in enumerate(lines, 1):
            # Look for loops using .length
            if re.search(r'for\s*\([^)]*\.length[^)]*\)', line) and not line.strip().startswith('//'):
                findings.append(PatternFinding(
                    severity=self.severity,
                    category=self.name,
                    title="Loop Over Unbounded Array",
                    description=self.description,
                    location=CodeLocation(str(file_path), i, line.strip()),
                    recommendation=self.recommendation,
                    references=self.references,
                    confidence="medium"
                ))

        return findings


class MissingZeroAddressCheckPattern(VulnerabilityPattern):
    """Detect missing zero address validation"""

    name = "Missing Zero Address Check"
    severity = Severity.LOW
    description = "Address parameter not validated against zero address"
    recommendation = "Add require(address != address(0)) for address parameters"
    references = ["Best Practice"]

    def check(self, file_path: Path, content: str) -> List[PatternFinding]:
        findings = []
        lines = content.split('\n')

        in_function = False
        func_line = 0
        has_zero_check = False
        address_params = []

        for i, line in enumerate(lines, 1):
            # Detect function with address parameters
            func_match = re.search(r'function\s+\w+\s*\(([^)]*address[^)]*)\)', line)
            if func_match:
                in_function = True
                func_line = i
                has_zero_check = False
                # Extract address parameter names
                params = func_match.group(1)
                address_params = re.findall(r'address\s+(\w+)', params)

            # Check for zero address validation
            if in_function and i > func_line and i < func_line + 10:
                if 'address(0)' in line or 'address(0x0)' in line:
                    has_zero_check = True

            # End of function
            if in_function and line.strip() == '}':
                if address_params and not has_zero_check:
                    findings.append(PatternFinding(
                        severity=self.severity,
                        category=self.name,
                        title="Missing Zero Address Validation",
                        description=f"Function has address parameter(s) {address_params} but no zero address check. {self.description}",
                        location=CodeLocation(str(file_path), func_line, lines[func_line-1].strip()),
                        recommendation=self.recommendation,
                        references=self.references,
                        confidence="low"
                    ))
                in_function = False

        return findings


class PatternChecker:
    """Main checker that runs all vulnerability patterns"""

    def __init__(self):
        # Register all pattern checkers (Top 10)
        self.patterns = [
            ReentrancyPattern(),
            AccessControlPattern(),
            UncheckedReturnPattern(),
            TxOriginPattern(),
            WeakRandomnessPattern(),
            TimestampDependencePattern(),
            DivisionBeforeMultiplicationPattern(),
            UnboundedLoopPattern(),
            MissingZeroAddressCheckPattern(),
        ]

    def check_file(self, file_path: Path) -> List[PatternFinding]:
        """Check a single Solidity file"""
        if not file_path.suffix == '.sol':
            return []

        try:
            content = file_path.read_text(encoding='utf-8')
        except Exception as e:
            print(f"Error reading {file_path}: {e}")
            return []

        findings = []
        for pattern in self.patterns:
            findings.extend(pattern.check(file_path, content))

        return findings

    def check_directory(self, dir_path: Path, recursive: bool = True) -> List[PatternFinding]:
        """Check all Solidity files in a directory"""
        findings = []

        pattern = "**/*.sol" if recursive else "*.sol"
        for sol_file in dir_path.glob(pattern):
            findings.extend(self.check_file(sol_file))

        return findings

    def check(self, target_path: str) -> Dict:
        """
        Check target (file or directory) for vulnerabilities

        Returns:
            Dictionary with findings categorized by severity
        """
        path = Path(target_path)

        if not path.exists():
            return {
                "error": f"Path not found: {target_path}",
                "findings": []
            }

        if path.is_file():
            findings = self.check_file(path)
        else:
            findings = self.check_directory(path)

        # Group by severity
        by_severity = {
            "critical": [],
            "high": [],
            "medium": [],
            "low": [],
            "informational": []
        }

        for finding in findings:
            by_severity[finding.severity.value].append(finding.to_dict())

        # Count by severity
        severity_counts = {k: len(v) for k, v in by_severity.items() if v}

        return {
            "success": True,
            "total_findings": len(findings),
            "findings_by_severity": severity_counts,
            "findings": by_severity
        }


def main():
    """CLI entry point"""
    if len(sys.argv) < 2:
        print("Usage: python check_patterns.py <target_path>")
        print("Example: python check_patterns.py src/")
        sys.exit(1)

    target = sys.argv[1]

    print(f"Running pattern-based vulnerability checks on: {target}")
    print("=" * 60)

    checker = PatternChecker()
    results = checker.check(target)

    if "error" in results:
        print(f"Error: {results['error']}")
        sys.exit(1)

    print(f"Total findings: {results['total_findings']}")
    print("\nFindings by severity:")
    for severity, count in results['findings_by_severity'].items():
        print(f"  {severity.upper()}: {count}")

    print("\n" + "=" * 60)
    print("Detailed findings:")
    print("=" * 60)

    # Print findings grouped by severity
    for severity in ['critical', 'high', 'medium', 'low', 'informational']:
        findings = results['findings'].get(severity, [])
        if not findings:
            continue

        print(f"\n{'='*60}")
        print(f"{severity.upper()} SEVERITY ({len(findings)} findings)")
        print('='*60)

        for finding in findings:
            print(f"\n[{finding['category']}] {finding['title']}")
            print(f"Location: {finding['location']}")
            print(f"Code: {finding['code_snippet']}")
            print(f"Description: {finding['description']}")
            print(f"Recommendation: {finding['recommendation']}")
            if finding['references']:
                print(f"References: {', '.join(finding['references'])}")
            print(f"Confidence: {finding['confidence']}")

    print(f"\n{'='*60}")
    print(f"Scan complete - {results['total_findings']} potential issues found")
    print("Note: These are pattern-based detections and may include false positives.")
    print("Manual review is recommended for all findings.")


if __name__ == "__main__":
    main()
