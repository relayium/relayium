// Elapsed wall time includes stalls and reconnects. Only net progress
// contributes to goodput, so rolling back and replaying cannot inflate it.
export class TransferSamples {
  private high = 0;
  private last: number;
  private peak = 0;
  private rates: number[] = [];

  constructor(private readonly start: number) { this.last = start; }

  sample(now: number, bytes: number) {
    const elapsed = Math.max(0, now - this.start);
    const interval = now - this.last;
    if (interval > 0) {
      const rate = Math.max(0, bytes - this.high) * 1000 / interval;
      this.high = Math.max(this.high, bytes);
      this.last = now;
      this.peak = Math.max(rate, this.peak);
      this.rates.push(rate);
      if (this.rates.length > 60) this.rates.shift();
    }
    return {elapsed, peak: this.peak, average: elapsed ? bytes * 1000 / elapsed : 0,
      rates: this.rates.slice()};
  }
}
