import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';

const appSource = readFileSync(new URL('./App.tsx', import.meta.url), 'utf8');
const newsletterForm = appSource.slice(
  appSource.indexOf('<section className="home-newsletter"'),
  appSource.indexOf('</section>', appSource.indexOf('<section className="home-newsletter"')),
);

describe('newsletter form consent accessibility', () => {
  it('hides the newsletter section unless the server content enables it', () => {
    expect(appSource).toContain('{content.newsletterEnabled === true && (');
  });

  it('starts unchecked and associates consent and feedback with labels', () => {
    expect(appSource).toContain('useState(false);');
    expect(newsletterForm).toContain('id="newsletter-email"');
    expect(newsletterForm).toContain('id="newsletter-consent"');
    expect(newsletterForm).toContain('htmlFor="newsletter-consent"');
    expect(newsletterForm).toContain('checked={newsletterConsent}');
    expect(newsletterForm).toContain('aria-required="true"');
    expect(newsletterForm).toContain('aria-describedby="newsletter-feedback"');
    expect(newsletterForm).toContain('id="newsletter-feedback"');
    expect(newsletterForm).toContain('aria-live="polite"');
  });

  it('rejects unchecked submission and gates the incentive on redemption readiness', () => {
    expect(appSource).toContain('if (!newsletterConsent)');
    expect(appSource).toContain('await subscribeToNewsletter(email, newsletterConsent)');
    expect(appSource).toContain('newsletterIncentive.enabled');
    expect(appSource).toContain('newsletterIncentive.redemptionConfigured');
    expect(newsletterForm).toContain('{newsletterIncentiveVisible && (');
    expect(newsletterForm).not.toContain('10% en tu primera compra');
  });
});
