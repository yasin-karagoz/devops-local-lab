# Supply chain: only trusted images run

The lab enforces a small but real admission policy set with [Kyverno](https://kyverno.io) v1.20. The question it answers before any pod starts: **is this image what its publisher built, and is the pod configured safely?**

Argo CD installs Kyverno ([`charts/kyverno`](../charts/kyverno/)) and the policies ([`charts/policies`](../charts/policies/)) from Git. Policies are enforced (`Deny`) in namespaces labelled `lab.devops/policy: enforced`. The chart creates one, `secure-apps`; label any other namespace to opt it in.

| Policy | Kind | Rule |
|---|---|---|
| `verify-image-signatures` | `ImageValidatingPolicy` | Every image must carry a valid keyless (Sigstore) signature from a trusted publisher. Tags are rewritten to the verified digest. |
| `disallow-latest-tag` | `ValidatingPolicy` | Images need a version tag or a digest; `latest` is refused, even with a digest. |
| `require-resources` | `ValidatingPolicy` | CPU and memory requests and a memory limit on every container. |
| `require-non-root` | `ValidatingPolicy` | `runAsNonRoot: true` and `allowPrivilegeEscalation: false`. |

The rules are CEL expressions, the same language as Kubernetes `ValidatingAdmissionPolicy`. Kyverno's `policies.kyverno.io/v1` types replace the older `ClusterPolicy`, which is deprecated in v1.20.

## Signatures without keys

Keyless signing (Sigstore) ties a signature to an **identity**, not a long-lived key:

1. The publisher's build gets a short-lived certificate from Fulcio for its OIDC identity (a Google service account, a GitHub Actions workflow).
2. It signs the image digest, and the signature is recorded in the public Rekor transparency log.
3. At admission, Kyverno checks the signature, the certificate chain and the log entry, and that the identity matches the policy.

There is no private key to store, rotate or leak. The trust decision is the list of identities in [`charts/policies/values.yaml`](../charts/policies/values.yaml):

```yaml
trustedPublishers:
  - name: distroless
    issuer: https://accounts.google.com
    subject: keyless@distroless.iam.gserviceaccount.com
```

The lab trusts Google's distroless images, which are signed this way. To trust images from your own GitHub Actions workflow, add:

```yaml
  - name: my-ci
    issuer: https://token.actions.githubusercontent.com
    subject: https://github.com/<owner>/<repo>/.github/workflows/release.yml@refs/heads/main
```

…and sign in that workflow with `cosign sign --yes <image>@<digest>` (with `permissions: id-token: write`).

**Why digests:** a tag can be moved to another image after it was checked. With `mutateDigest`, the pod runs `image:tag@sha256:…`, the exact bytes that were verified.

## Try it

```bash
kubectl -n secure-apps run ok --image=gcr.io/distroless/static-debian12:nonroot --dry-run=server -o yaml \
  --overrides='{"spec":{"containers":[{"name":"ok","image":"gcr.io/distroless/static-debian12:nonroot",
    "resources":{"requests":{"cpu":"10m","memory":"16Mi"},"limits":{"memory":"32Mi"}},
    "securityContext":{"runAsNonRoot":true,"allowPrivilegeEscalation":false}}]}}' | grep image:
# image: gcr.io/distroless/static-debian12:nonroot@sha256:...   ← admitted, pinned

kubectl -n secure-apps run bad --image=busybox:1.37 --dry-run=server
# denied: image is not signed by a trusted publisher
```

`make test` runs five such checks: a signed image is admitted and pinned, and an unsigned image, `latest`, missing requests and possible root are each denied.

## How this maps to a managed platform

The same idea exists as a managed service on the big clouds, such as Binary Authorization on Google Cloud: attestations on image digests, checked at admission against a policy per cluster or namespace. Kyverno with Sigstore is the open-source, cloud-neutral equivalent, and it runs on a laptop.

## Limits

- Init containers and ephemeral containers are not checked by the signature policy yet (`images.containers` only).
- Verification needs internet access to the registry, Fulcio's trust root and Rekor. An offline cluster would mirror the trust root (`tuf`/`trustedRoot` settings) and use a private log.
- Policies apply to Pods; Kyverno also generates the matching rules for Deployments and other controllers, so a bad Deployment fails when its pods are created.
