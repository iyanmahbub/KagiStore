# KagiStore website

This is a plain static site: `index.html` and `styles.css` have no build step, package install, or runtime JavaScript. The project’s XcodeGen app sources are explicitly scoped to `KagiStore/`, so this folder stays outside every Xcode target.

## Preview

From the repository root, run `python3 -m http.server 8000 --directory website` and open `http://localhost:8000` in a browser.

## GitHub Pages

The `KagiStore Website` workflow uploads this folder as a Pages artifact and deploys it from `develop` after changes to `website/`, or when run manually. In the repository’s Pages settings, select **GitHub Actions** as the deployment source if it is not already selected. No app build or source-feed service is required to publish the site.
