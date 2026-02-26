#!/usr/bin/env python3
"""
Slither Integration Script

Runs Slither static analysis tool on Solidity contracts and parses the output.
Automatically detects Foundry/Hardhat projects and handles JSON output parsing.
"""

import json
import subprocess
import sys
from pathlib import Path
from typing import Dict, List, Optional
from dataclasses import dataclass, asdict
from enum import Enum


class Severity(Enum):
    """Vulnerability severity levels"""
    CRITICAL = "critical"
    HIGH = "high"
    MEDIUM = "medium"
    LOW = "low"
    INFORMATIONAL = "informational"
    OPTIMIZATION = "optimization"


@dataclass
class Finding:
    """Represents a single vulnerability finding"""
    severity: str
    title: str
    description: str
    location: str
    detector: str
    impact: str
    confidence: str
    references: List[str]

    def to_dict(self) -> Dict:
        return asdict(self)


class ProjectType(Enum):
    """Supported project types"""
    FOUNDRY = "foundry"
    HARDHAT = "hardhat"
    UNKNOWN = "unknown"


class SlitherRunner:
    """Runs Slither and parses its output"""

    # Map Slither impact levels to our severity
    IMPACT_TO_SEVERITY = {
        "High": Severity.CRITICAL,
        "Medium": Severity.HIGH,
        "Low": Severity.MEDIUM,
        "Informational": Severity.INFORMATIONAL,
        "Optimization": Severity.OPTIMIZATION,
    }

    # Detectors to exclude (common false positives)
    EXCLUDED_DETECTORS = [
        "solc-version",  # Solidity version checks often too strict
        "pragma",  # Pragma directive formatting
        "naming-convention",  # Naming style (not security)
    ]

    def __init__(self, target_path: str, exclude_dependencies: bool = True):
        self.target_path = Path(target_path)
        self.exclude_dependencies = exclude_dependencies
        self.project_type = self._detect_project_type()

    def _detect_project_type(self) -> ProjectType:
        """Detect if project is Foundry or Hardhat based"""
        # Check current directory and parents
        current = self.target_path if self.target_path.is_dir() else self.target_path.parent

        while current != current.parent:
            if (current / "foundry.toml").exists():
                return ProjectType.FOUNDRY
            if (current / "hardhat.config.js").exists() or (current / "hardhat.config.ts").exists():
                return ProjectType.HARDHAT
            current = current.parent

        return ProjectType.UNKNOWN

    def _build_slither_command(self) -> List[str]:
        """Build Slither command based on project type"""
        cmd = ["slither", str(self.target_path)]

        # Output format
        cmd.extend(["--json", "-"])

        # Exclude dependencies to reduce noise
        if self.exclude_dependencies:
            cmd.append("--exclude-dependencies")

        # Filter out excluded detectors
        if self.EXCLUDED_DETECTORS:
            cmd.append(f"--exclude={','.join(self.EXCLUDED_DETECTORS)}")

        # Project-specific options
        if self.project_type == ProjectType.FOUNDRY:
            # Foundry projects often use remappings
            cmd.append("--foundry-out-directory=out")
        elif self.project_type == ProjectType.HARDHAT:
            cmd.append("--hardhat-cache-directory=cache")

        return cmd

    def run(self) -> Dict:
        """
        Run Slither and return parsed results

        Returns:
            Dictionary with findings categorized by severity
        """
        try:
            # Check if Slither is installed
            subprocess.run(
                ["slither", "--version"],
                capture_output=True,
                check=True
            )
        except (subprocess.CalledProcessError, FileNotFoundError):
            return {
                "error": "Slither is not installed. Install with: pip install slither-analyzer",
                "findings": []
            }

        # Build and run command
        cmd = self._build_slither_command()

        try:
            result = subprocess.run(
                cmd,
                capture_output=True,
                text=True,
                timeout=300  # 5 minute timeout
            )

            # Slither may return non-zero even on success if it finds issues
            # So we don't check returncode here

            if not result.stdout:
                return {
                    "error": f"Slither produced no output. Stderr: {result.stderr}",
                    "findings": []
                }

            # Parse JSON output
            slither_output = json.loads(result.stdout)

        except subprocess.TimeoutExpired:
            return {
                "error": "Slither analysis timed out after 5 minutes",
                "findings": []
            }
        except json.JSONDecodeError as e:
            return {
                "error": f"Failed to parse Slither JSON output: {e}",
                "raw_output": result.stdout[:1000],  # First 1000 chars
                "findings": []
            }
        except Exception as e:
            return {
                "error": f"Unexpected error running Slither: {e}",
                "findings": []
            }

        # Parse findings
        findings = self._parse_slither_output(slither_output)

        return {
            "success": True,
            "project_type": self.project_type.value,
            "total_findings": len(findings),
            "findings_by_severity": self._group_by_severity(findings),
            "findings": [f.to_dict() for f in findings]
        }

    def _parse_slither_output(self, slither_output: Dict) -> List[Finding]:
        """Parse Slither JSON output into Finding objects"""
        findings = []

        # Slither puts results in the "results" key
        if "results" not in slither_output:
            return findings

        detectors = slither_output["results"].get("detectors", [])

        for detector in detectors:
            # Skip if low confidence and low impact
            if detector.get("confidence") == "Low" and detector.get("impact") in ["Low", "Informational"]:
                continue

            # Extract location info
            elements = detector.get("elements", [])
            location = "Unknown"
            if elements:
                first_elem = elements[0]
                source_mapping = first_elem.get("source_mapping", {})
                filename = source_mapping.get("filename_short", source_mapping.get("filename", ""))
                lines = source_mapping.get("lines", [])
                if filename and lines:
                    location = f"{filename}:{lines[0]}" if lines else filename

            # Map severity
            impact = detector.get("impact", "Low")
            severity = self.IMPACT_TO_SEVERITY.get(impact, Severity.LOW)

            # Build references
            references = []
            if detector.get("check"):
                references.append(f"Slither Detector: {detector['check']}")

            finding = Finding(
                severity=severity.value,
                title=detector.get("check", "Unknown Issue"),
                description=detector.get("description", ""),
                location=location,
                detector=detector.get("check", "unknown"),
                impact=impact,
                confidence=detector.get("confidence", ""),
                references=references
            )

            findings.append(finding)

        return findings

    def _group_by_severity(self, findings: List[Finding]) -> Dict[str, int]:
        """Group findings by severity and count them"""
        counts = {s.value: 0 for s in Severity}

        for finding in findings:
            counts[finding.severity] += 1

        # Remove zero counts
        return {k: v for k, v in counts.items() if v > 0}


def main():
    """CLI entry point"""
    if len(sys.argv) < 2:
        print("Usage: python run_slither.py <target_path>")
        print("Example: python run_slither.py src/Settlement.sol")
        sys.exit(1)

    target = sys.argv[1]

    print(f"Running Slither analysis on: {target}")
    print("=" * 60)

    runner = SlitherRunner(target)
    results = runner.run()

    if "error" in results:
        print(f"Error: {results['error']}")
        sys.exit(1)

    print(f"Project type: {results['project_type']}")
    print(f"Total findings: {results['total_findings']}")
    print("\nFindings by severity:")

    for severity, count in results['findings_by_severity'].items():
        print(f"  {severity.upper()}: {count}")

    print("\n" + "=" * 60)
    print("Detailed findings:")
    print("=" * 60)

    for finding in results['findings']:
        print(f"\n[{finding['severity'].upper()}] {finding['title']}")
        print(f"Location: {finding['location']}")
        print(f"Impact: {finding['impact']} | Confidence: {finding['confidence']}")
        print(f"Description: {finding['description'][:200]}...")

    # Output JSON for programmatic use
    with open("slither_results.json", "w") as f:
        json.dump(results, f, indent=2)

    print(f"\nFull results saved to: slither_results.json")


if __name__ == "__main__":
    main()
