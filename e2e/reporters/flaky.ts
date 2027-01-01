import { appendFileSync } from 'node:fs';
import type { FullResult, Reporter, TestCase, TestResult } from '@playwright/test/reporter';

/** Surfaces tests that passed only on a retry, so flakes are visible. */
export default class FlakyReporter implements Reporter {
  private readonly flaky: string[] = [];

  onTestEnd(test: TestCase, result: TestResult): void {
    if (result.status === 'passed' && result.retry > 0) {
      const title = test.titlePath().filter(Boolean).join(' › ');
      const line = `${title} (retry ${result.retry})`;
      this.flaky.push(line);
      console.log(`::warning title=Flaky test::${line}`);
    }
  }

  onEnd(_result: FullResult): void {
    if (this.flaky.length === 0) return;
    const md = `### Flaky tests this run (${this.flaky.length})\n` + this.flaky.map((t) => `- ${t}`).join('\n') + '\n';
    console.log(md);
    if (process.env.GITHUB_STEP_SUMMARY) appendFileSync(process.env.GITHUB_STEP_SUMMARY, md);
  }
}
