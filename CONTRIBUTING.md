# Contributing to Harf

Thanks for helping improve Arabic and mixed-direction terminal work on macOS. Harf is an early prototype, so focused bug reports and small, reviewable pull requests are especially useful.

## Before opening an issue

- Include your macOS version, Mac model, and Harf version.
- Describe what you expected and what happened. For rendering issues, include a short reproduction and a screenshot with private terminal content removed.
- Mention which shell or interactive CLI was involved.
- Do not attach logs containing credentials, private prompts, or customer data.

## Build and review a change

Harf requires macOS 14 or later and Swift 6.2 or newer. From the repository root:

```sh
swift test
Scripts/build-app.sh
```

For changes to terminal input, shaping, cell mapping, or selection, add a focused test when feasible. Keep performance costs clear, especially for work performed on each output batch, redraw, or timer tick. Do not add dependencies without explaining why they are needed.

Open a pull request with a short summary, the behavior you verified, and any known limitations. Contributions are licensed under the repository's MIT License.
