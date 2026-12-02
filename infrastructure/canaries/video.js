// Course video check (improvement plan OPS-5, M8 step 33).
// Every 5 minutes: load one course video's Bunny player page the way the LMS
// embeds it (with the LMS as referrer). Fails if Bunny is down, the library's
// allowed-referrer setting blocks the LMS, or the video has gone.
const https = require('https');
const synthetics = require('Synthetics');

function get(url, referer) {
  return new Promise((resolve, reject) => {
    const req = https.get(url, {
      headers: { 'Referer': referer, 'User-Agent': 'lms-staging-canary', 'Accept': 'text/html' },
      timeout: 15000,
    }, (res) => {
      let text = '';
      res.on('data', (chunk) => { text += chunk; });
      res.on('end', () => resolve({ status: res.statusCode, text }));
    });
    req.on('timeout', () => req.destroy(new Error('video page timed out after 15 s')));
    req.on('error', reject);
  });
}

exports.handler = async () => {
  await synthetics.executeStep('video-player', async () => {
    const res = await get(process.env.VIDEO_URL, `${process.env.SITE_URL}/`);
    if (res.status !== 200) throw new Error(`video player answered ${res.status}`);
    if (res.text.length < 500) throw new Error(`video player page is only ${res.text.length} bytes`);
    const expect = process.env.EXPECT_TEXT;
    if (expect && !res.text.includes(expect)) throw new Error(`video player page lacks "${expect}"`);
  });
};
