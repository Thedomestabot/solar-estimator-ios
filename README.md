# Solar Estimator for iPhone

Native Swift app. Scan the usage graph on an electric bill, check the numbers, size the system and share a PDF quote.

- Data nodes apply to cash and loan quotes only. Their $400 monthly minimum is guaranteed by the node company.
- `Core` holds the pricing math and the graph reader, with tests that check the results.
- `App` holds the screens.
- Every push to `main` builds an unsigned `SolarEstimator.ipa`. Download it from Releases.
- Add `[shots]` to a commit message to also get simulator screenshots.

The IPA is unsigned. Sign it with your own Apple ID when you install it.
