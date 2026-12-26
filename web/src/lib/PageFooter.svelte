<script lang="ts">
  import { lang, legalUrl, messages, pageUrl, type Messages } from "./i18n.svelte";
  import { navigate, PRICING_PATH, APPS_PATH } from "./router.svelte";

  // Fineprint text differs per page (realtime E2E vs at-rest encryption story),
  // so it's passed in rather than read from a fixed i18n key.
  let { fineprint }: { fineprint: string } = $props();

  const t = $derived<Messages>(messages[lang()]);
</script>

<footer>
  <!-- Named so it is distinguishable from the top nav in a landmark list; both
       were unnamed navigation landmarks, which is the same as having neither. -->
  <nav class="legal" aria-label={t.nav.footerLabel}>
    <a href={APPS_PATH} onclick={(e) => { e.preventDefault(); navigate("apps"); }}>{t.nav.appsTab}</a>
    <a href={PRICING_PATH} onclick={(e) => { e.preventDefault(); navigate("pricing"); }}>{t.pricingPage.navLink}</a>
    <!-- The 36 generated guides had no entry point from any SPA route: read the
         six cards on /cli and there was no way to reach the other 30. Trailing
         slash because the hub is a generated directory and the bare form 301s. -->
    <a href={pageUrl("guides", lang()) + "/"}>{t.learn.hub}</a>
    <!-- Trailing slash for the same reason as the Guides hub above: /releases/
         is a generated directory and the bare form 301s. -->
    <a href={pageUrl("releases", lang()) + "/"}>{t.legal.releases}</a>
    <a href={lang() === "zh" ? "/zh/transfer-modes/" : "/transfer-modes/"}>{lang() === "zh" ? "传输方式" : "Transfer modes"}</a>
    <a href={lang() === "zh" ? "/zh/about/" : "/about/"}>{lang() === "zh" ? "关于" : "About"}</a>
    <a href={legalUrl("support", lang())}>{t.legal.support}</a>
    <a href={legalUrl("security", lang())}>{t.legal.security}</a>
    <a href={legalUrl("privacy", lang())}>{t.legal.privacy}</a>
    <a href={legalUrl("terms", lang())}>{t.legal.terms}</a>
    <a href="https://github.com/relayium/relayium" target="_blank" rel="noopener noreferrer">GitHub</a>
  </nav>
  <span class="fineprint">{fineprint}</span>
</footer>

<style>
  footer {
    margin-top: var(--space-8); padding-top: var(--space-5); border-top: 1px solid var(--border);
    display: flex; flex-direction: column; align-items: center; gap: var(--space-3);
    font-size: 12.5px; color: var(--text); text-align: center;
  }
  footer .legal { display: flex; flex-wrap: wrap; gap: 16px; justify-content: center; }
  footer .legal a { color: var(--text-h); text-decoration: none; }
  footer .legal a:hover { color: var(--accent-fg); }
  footer .fineprint { max-width: 60ch; }

  /* ── Settings-shell form ──────────────────────────────────────────────────
     Quiet 11px metadata at the foot of the 660px column, aligned with the rows
     above it. Every link stays, in the same order. */
  :global(.appshell.shell) footer {
    margin-block-start: var(--space-7);
    padding-block-start: var(--space-4);
    align-items: flex-start;
    gap: var(--space-2);
    font-size: 11.5px;
    text-align: start;
  }
  :global(.appshell.shell) footer .legal { justify-content: flex-start; gap: var(--space-2) var(--space-4); }
  :global(.appshell.shell) footer .fineprint { max-width: 70ch; }
</style>
