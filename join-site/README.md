# join.splt-app.com

The address new invite links use: `https://join.splt-app.com/#<invite>`. It is a few static files and is not live yet.

- With a version of Splt that claims this address, tapping an invite opens the app.
- Without Splt, or with an older version, `index.html` forwards to `https://splt-app.com/b/#<invite>`, the invite page. The part after the `#` is never sent to a server.

Balance links and replies stay on `splt-app.com`.

| File | What it's for |
| --- | --- |
| `.well-known/apple-app-site-association` | Tells iPhones that Splt opens every link here |
| `index.html`, `join.css`, `favicon.svg` | The page that forwards |
| `CNAME` | The address, for GitHub Pages |
| `.nojekyll` | Makes GitHub Pages publish the `.well-known` folder |

After changing the script in `index.html`, run `node website/assets/test/join-site.mjs --pin-csp`, then the same without `--pin-csp`.

## Which host

Both are free for this. GitHub Pages is the simpler choice, because `splt-app.com` already uses it.

| | A second GitHub Pages repository | Cloudflare Pages |
| --- | --- | --- |
| Cost | Free. The repository must be public on a free account. | Free plan |
| What you need | One new public repository. This repository can't do it, because a repository has one Pages site. | A Pages project in the Cloudflare account that has the domain |
| DNS record | You add one CNAME, **DNS only** | Cloudflare adds a CNAME, usually **proxied** |
| Updating | Push the changed files | Upload the folder again, or connect a repository |
| Watch out for | Turn on Enforce HTTPS | A proxied address goes through Cloudflare's settings for the whole domain, such as redirects, caching and features that add scripts. Keep those off here. |

## Set it up with GitHub Pages

1. Make a new public repository, such as `splt-join`.
2. Put everything in this folder at its top level, with the hidden `.well-known` folder and `.nojekyll` file.
3. In the repository, open Settings, then Pages. Under Build and deployment choose Deploy from a branch, then `main` and `/ (root)`.
4. On the same page, set Custom domain to `join.splt-app.com`. Do this before the DNS record, so nobody else can take the address.
5. In Cloudflare, open the DNS records of `splt-app.com` and add:

   | Type | Name | Target | Proxy status |
   | --- | --- | --- | --- |
   | CNAME | `join` | `harrypakhale98.github.io` | DNS only |

6. Wait for GitHub to make the certificate, then turn on Enforce HTTPS. It can take up to a day.

## Or with Cloudflare Pages

1. In Cloudflare, make a Pages project by direct upload and upload this folder, hidden files included.
2. In the project, open Custom domains and add `join.splt-app.com`. Cloudflare adds the DNS record. Don't add it by hand first, or the address shows an error.
3. Check that no redirect, cache or script feature of the domain touches `join.splt-app.com`.

## Check it before any app uses it

```sh
curl -sI https://join.splt-app.com/.well-known/apple-app-site-association
```

- The first line must say `200`. Apple doesn't follow a redirect for this file, so `301` or `302` means links won't open Splt.
- The address must have a valid certificate and be open to everyone, because Apple's own servers fetch the file.
- Open `https://join.splt-app.com/` and see "Splt invites open here". Then open a real invite there, and it should end on `splt-app.com/b/`.

The app needs `applinks:join.splt-app.com` in its Associated Domains. Put the site up before releasing that version. iPhones ask for the file when the app is installed, and about once a week after that, so a mistake here can take days to clear.

Apple's pages: [Supporting associated domains](https://developer.apple.com/documentation/xcode/supporting-associated-domains) and [TN3155: Debugging universal links](https://developer.apple.com/documentation/technotes/tn3155-debugging-universal-links).
