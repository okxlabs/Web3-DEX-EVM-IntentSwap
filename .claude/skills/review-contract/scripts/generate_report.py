#!/usr/bin/env python3
"""
Audit Report Generator

Generates comprehensive security audit reports in Markdown and JSON formats.
Combines findings from multiple sources (Slither, pattern checks, manual review).
"""

import json
import sys
from datetime import datetime
from pathlib import Path
from typing import Dict, List, Optional
from dataclasses import dataclass
from collections import defaultdict


@dataclass
class ReportConfig:
    """Configuration for report generation"""
    project_name: str
    target_path: str
    report_format: str = "markdown"  # markdown, json, both
    include_code_snippets: bool = True
    include_recommendations: bool = True
    output_file: Optional[str] = None


class ReportGenerator:
    """Generates audit reports from findings"""

    SEVERITY_ORDER = ['critical', 'high', 'medium', 'low', 'informational']
    SEVERITY_EMOJI = {
        'critical': '🔴',
        'high': '🟠',
        'medium': '🟡',
        'low': '🔵',
        'informational': '⚪'
    }

    def __init__(self, config: ReportConfig):
        self.config = config
        self.findings = []
        self.metadata = {
            "generated_at": datetime.now().isoformat(),
            "project": config.project_name,
            "target": config.target_path
        }

    def add_findings(self, source: str, findings: Dict):
        """Add findings from a source (Slither, pattern check, etc.)"""
        self.findings.append({
            "source": source,
            "data": findings
        })

    def _aggregate_findings(self) -> Dict:
        """Aggregate findings from all sources"""
        aggregated = {
            "by_severity": defaultdict(list),
            "by_category": defaultdict(list),
            "total": 0
        }

        for source in self.findings:
            source_name = source["source"]
            data = source["data"]

            # Handle different data structures
            if "findings" in data:
                if isinstance(data["findings"], dict):
                    # Pattern checker format: findings = {severity: [items]}
                    for severity, items in data["findings"].items():
                        for item in items:
                            item["source"] = source_name
                            aggregated["by_severity"][severity].append(item)
                            category = item.get("category", "Unknown")
                            aggregated["by_category"][category].append(item)
                            aggregated["total"] += 1
                elif isinstance(data["findings"], list):
                    # Slither format: findings = [items]
                    for item in data["findings"]:
                        severity = item.get("severity", "informational")
                        item["source"] = source_name
                        aggregated["by_severity"][severity].append(item)
                        category = item.get("category", item.get("detector", "Unknown"))
                        aggregated["by_category"][category].append(item)
                        aggregated["total"] += 1

        return aggregated

    def generate_markdown(self) -> str:
        """Generate Markdown format report"""
        aggregated = self._aggregate_findings()

        # Build markdown report
        lines = []

        # Header
        lines.append("# Security Audit Report")
        lines.append("")
        lines.append(f"**Project**: {self.config.project_name}")
        lines.append(f"**Target**: {self.config.target_path}")
        lines.append(f"**Generated**: {datetime.now().strftime('%Y-%m-%d %H:%M:%S')}")
        lines.append("")

        # Executive Summary
        lines.append("## Executive Summary")
        lines.append("")
        lines.append(f"Total findings: **{aggregated['total']}**")
        lines.append("")
        lines.append("### Findings by Severity")
        lines.append("")

        for severity in self.SEVERITY_ORDER:
            count = len(aggregated["by_severity"].get(severity, []))
            if count > 0:
                emoji = self.SEVERITY_EMOJI.get(severity, '')
                lines.append(f"- {emoji} **{severity.upper()}**: {count}")

        lines.append("")

        # Risk Assessment
        lines.append("### Overall Risk Assessment")
        lines.append("")
        risk_level = self._assess_risk(aggregated)
        lines.append(f"**Risk Level**: {risk_level}")
        lines.append("")

        # Detailed Findings
        lines.append("---")
        lines.append("")
        lines.append("## Detailed Findings")
        lines.append("")

        finding_number = 1
        for severity in self.SEVERITY_ORDER:
            findings = aggregated["by_severity"].get(severity, [])
            if not findings:
                continue

            lines.append(f"### {severity.upper()} Severity ({len(findings)} findings)")
            lines.append("")

            for finding in findings:
                lines.append(f"#### {finding_number}. {finding.get('title', 'Untitled Issue')}")
                lines.append("")

                # Location
                location = finding.get('location', 'Unknown')
                lines.append(f"**Location**: `{location}`")
                lines.append("")

                # Source
                source = finding.get('source', 'Unknown')
                lines.append(f"**Detected by**: {source}")
                lines.append("")

                # Description
                description = finding.get('description', 'No description available')
                lines.append(f"**Description**:")
                lines.append("")
                lines.append(description)
                lines.append("")

                # Code snippet
                if self.config.include_code_snippets:
                    snippet = finding.get('code_snippet', '')
                    if snippet:
                        lines.append("**Code**:")
                        lines.append("```solidity")
                        lines.append(snippet)
                        lines.append("```")
                        lines.append("")

                # Impact
                impact = finding.get('impact', '')
                if impact:
                    lines.append(f"**Impact**: {impact}")
                    lines.append("")

                # Recommendation
                if self.config.include_recommendations:
                    recommendation = finding.get('recommendation', '')
                    if recommendation:
                        lines.append("**Recommendation**:")
                        lines.append("")
                        lines.append(recommendation)
                        lines.append("")

                # References
                references = finding.get('references', [])
                if references:
                    lines.append("**References**:")
                    for ref in references:
                        if ref.startswith('http'):
                            lines.append(f"- [{ref}]({ref})")
                        else:
                            lines.append(f"- {ref}")
                    lines.append("")

                lines.append("---")
                lines.append("")
                finding_number += 1

        # Summary by Category
        lines.append("## Summary by Category")
        lines.append("")

        for category, findings in sorted(aggregated["by_category"].items()):
            lines.append(f"### {category} ({len(findings)})")
            lines.append("")
            severity_breakdown = defaultdict(int)
            for finding in findings:
                severity_breakdown[finding.get('severity', 'informational')] += 1

            for severity in self.SEVERITY_ORDER:
                count = severity_breakdown.get(severity, 0)
                if count > 0:
                    lines.append(f"- {severity.capitalize()}: {count}")
            lines.append("")

        # Recommendations
        lines.append("---")
        lines.append("")
        lines.append("## Overall Recommendations")
        lines.append("")
        lines.append("1. **Critical Issues**: Address all critical findings immediately before deployment")
        lines.append("2. **High Issues**: Review and fix high-severity findings as they pose significant risks")
        lines.append("3. **Medium Issues**: Plan fixes for medium-severity issues in near term")
        lines.append("4. **Low Issues**: Consider addressing during regular maintenance")
        lines.append("5. **Best Practices**: Implement informational suggestions to improve code quality")
        lines.append("")

        # Methodology
        lines.append("---")
        lines.append("")
        lines.append("## Audit Methodology")
        lines.append("")
        lines.append("This audit was conducted using:")
        lines.append("")
        sources = set(f["source"] for f in self.findings)
        for source in sorted(sources):
            lines.append(f"- {source}")
        lines.append("")
        lines.append("The audit follows industry best practices and checks against:")
        lines.append("- OWASP Smart Contract Top 10")
        lines.append("- Smart Contract Weakness Classification (SWC)")
        lines.append("- ConsenSys Best Practices")
        lines.append("")

        # Disclaimer
        lines.append("---")
        lines.append("")
        lines.append("## Disclaimer")
        lines.append("")
        lines.append("This audit report is not a guarantee of security. It represents a point-in-time assessment")
        lines.append("of the reviewed code. Smart contract security is an ongoing process that requires:")
        lines.append("")
        lines.append("- Regular security reviews")
        lines.append("- Comprehensive testing")
        lines.append("- Bug bounty programs")
        lines.append("- Monitoring and incident response procedures")
        lines.append("")
        lines.append("The authors of this report are not responsible for any losses or damages arising from")
        lines.append("the use of the audited contracts.")
        lines.append("")

        # Footer
        lines.append("---")
        lines.append("")
        lines.append("**Report Generated by**: Claude Code review-contract skill")
        lines.append(f"**Report Version**: 1.0")
        lines.append(f"**Date**: {datetime.now().strftime('%Y-%m-%d')}")

        return '\n'.join(lines)

    def generate_json(self) -> str:
        """Generate JSON format report"""
        aggregated = self._aggregate_findings()

        report = {
            "metadata": self.metadata,
            "summary": {
                "total_findings": aggregated["total"],
                "by_severity": {
                    severity: len(aggregated["by_severity"].get(severity, []))
                    for severity in self.SEVERITY_ORDER
                },
                "risk_level": self._assess_risk(aggregated)
            },
            "findings": {
                severity: aggregated["by_severity"].get(severity, [])
                for severity in self.SEVERITY_ORDER
            },
            "categories": {
                category: len(findings)
                for category, findings in aggregated["by_category"].items()
            }
        }

        return json.dumps(report, indent=2)

    def _assess_risk(self, aggregated: Dict) -> str:
        """Assess overall risk level based on findings"""
        critical = len(aggregated["by_severity"].get("critical", []))
        high = len(aggregated["by_severity"].get("high", []))
        medium = len(aggregated["by_severity"].get("medium", []))

        if critical > 0:
            return "🔴 CRITICAL - Immediate action required"
        elif high >= 3:
            return "🟠 HIGH - Significant risks present"
        elif high > 0 or medium >= 5:
            return "🟡 MEDIUM - Some risks to address"
        elif medium > 0:
            return "🔵 LOW - Minor issues present"
        else:
            return "🟢 MINIMAL - No major issues detected"

    def generate(self) -> str:
        """Generate report based on configuration"""
        if self.config.report_format == "json":
            return self.generate_json()
        elif self.config.report_format == "markdown":
            return self.generate_markdown()
        elif self.config.report_format == "both":
            # Return markdown, but also save JSON
            if self.config.output_file:
                base = Path(self.config.output_file).stem
                json_file = f"{base}.json"
                with open(json_file, 'w') as f:
                    f.write(self.generate_json())
                print(f"JSON report saved to: {json_file}")
            return self.generate_markdown()
        else:
            raise ValueError(f"Unknown format: {self.config.report_format}")

    def save(self, content: str):
        """Save report to file"""
        if self.config.output_file:
            output_path = Path(self.config.output_file)
            output_path.write_text(content, encoding='utf-8')
            print(f"Report saved to: {output_path}")
        else:
            print(content)


def load_findings_file(file_path: str) -> Dict:
    """Load findings from a JSON file"""
    try:
        with open(file_path, 'r') as f:
            return json.load(f)
    except Exception as e:
        print(f"Error loading {file_path}: {e}")
        return {}


def main():
    """CLI entry point"""
    if len(sys.argv) < 2:
        print("Usage: python generate_report.py <project_name> [options]")
        print("\nOptions:")
        print("  --slither <file>       Path to Slither results JSON")
        print("  --patterns <file>      Path to pattern check results JSON")
        print("  --target <path>        Target path that was audited")
        print("  --format <fmt>         Report format: markdown, json, both (default: markdown)")
        print("  --output <file>        Output file path (default: stdout)")
        print("\nExample:")
        print("  python generate_report.py MyProject --slither slither_results.json --patterns pattern_results.json --output report.md")
        sys.exit(1)

    project_name = sys.argv[1]
    args = sys.argv[2:]

    # Parse arguments
    config = ReportConfig(
        project_name=project_name,
        target_path=".",
        report_format="markdown"
    )

    slither_file = None
    patterns_file = None

    i = 0
    while i < len(args):
        if args[i] == "--slither" and i + 1 < len(args):
            slither_file = args[i + 1]
            i += 2
        elif args[i] == "--patterns" and i + 1 < len(args):
            patterns_file = args[i + 1]
            i += 2
        elif args[i] == "--target" and i + 1 < len(args):
            config.target_path = args[i + 1]
            i += 2
        elif args[i] == "--format" and i + 1 < len(args):
            config.report_format = args[i + 1]
            i += 2
        elif args[i] == "--output" and i + 1 < len(args):
            config.output_file = args[i + 1]
            i += 2
        else:
            i += 1

    # Generate report
    print("Generating audit report...")
    print("=" * 60)

    generator = ReportGenerator(config)

    # Load findings from files
    if slither_file:
        slither_results = load_findings_file(slither_file)
        if slither_results:
            generator.add_findings("Slither Static Analysis", slither_results)
            print(f"✓ Loaded Slither findings from {slither_file}")

    if patterns_file:
        pattern_results = load_findings_file(patterns_file)
        if pattern_results:
            generator.add_findings("Pattern-Based Checks", pattern_results)
            print(f"✓ Loaded pattern check findings from {patterns_file}")

    if not slither_file and not patterns_file:
        print("Warning: No findings files provided. Report will be empty.")
        print("Use --slither and/or --patterns to include findings.")

    print("\nGenerating report...")
    content = generator.generate()

    print("\n" + "=" * 60)
    generator.save(content)


if __name__ == "__main__":
    main()
