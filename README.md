# Solar Estimator for iPhone

Native Swift app. Scan the usage graph on an electric bill, check the numbers, size the system and share a PDF quote.

- `Core` holds the pricing math and the graph reader, with tests that compare them to the website's results.
- `App` holds the screens.
- Every push to `main` builds an unsigned `SolarEstimator.ipa`. Find it under Actions, in the run's Artifacts.
- Add `[shots]` to a commit message to also get simulator screenshots.

The IPA is unsigned. Sign it with your own Apple ID when you install it.
