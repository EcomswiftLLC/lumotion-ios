# Lumotion: AdMob ids

Ecom Swift AdMob account, publisher `pub-8621573128492952`. The app uses a banner only.

| Item | Name in AdMob | Id |
|---|---|---|
| iOS app | Photo Animator & Cinemagraph: Lumotion | `ca-app-pub-8621573128492952~9505075957` |
| Banner ad unit | Lumotion Home Banner | `ca-app-pub-8621573128492952/7461045749` |

- `Config/Release.xcconfig` holds these two ids (`ADMOB_APP_ID`, `ADMOB_BANNER_UNIT_ID`). `Config/Debug.xcconfig` keeps Google's public test ids. `.github/workflows/release.yml` refuses test ids in a release.
- `app-ads.txt` already lists this publisher id at https://ecomswiftllc.github.io/app-ads.txt (shared by every app of the account). Set the developer website of the App Store listing so Apple and AdMob can match it.
- Recommended in AdMob: maximum ad content rating General or Parental Guidance and block sensitive categories, to match the 4+ age rating.
- The banner appears on Home only, never over editing controls, and no ad is shown during the welcome screen.
