# Single-node RKE2 with Terraform

`terraform apply` turns the Linux machine it runs on into an RKE2 cluster and points your `kubectl` at it.
`terraform destroy` removes it again.

| Component | Notes |
|---|---|
| RKE2 | Newest release in the `latest` channel unless pinned |
| Cilium | CNI and kube-proxy replacement |
| Traefik | Default ingress class, on the node's own IP, TCP 80 and 443 |
| local-path-provisioner | StorageClass `local-path`; default when NFS is not configured |
| NFS CSI driver | Always installed; StorageClass `nfs-csi` (default) only when NFS is configured |
| cert-manager | ClusterIssuer `selfsigned`, plus `letsencrypt-production` with a Cloudflare token |
| VictoriaMetrics operator | The operator only; no metrics database is created |
| kube-prometheus-stack | Only with `kubepromstack = true`; Grafana gets its own web address |
| Authelia | Only with `authelia = true`; login portal and single sign-on |
| Utilities on the node | kubectl, helm, cilium, k9s, kubectx, kubens, stern |

## Requirements

- **Node:** Ubuntu or another systemd Linux on x86_64 or arm64, passwordless sudo, ports 80 and 443 free.
- **Disk:** 20 GB or more recommended. The images alone use about 5 GB, or 8 GB with kube-prometheus-stack; the install stops
  early if less than 10 GB is free. Use an SSD:
  etcd waits on every disk write, so slow storage makes installs and the Kubernetes API sluggish.
- **Terraform 1.9+** on the node; `bootstrap.sh` installs it. `kubectl` is installed by the apply.

## Use

Run everything on the machine that will become the node. Terraform works on that machine only; no SSH is involved.

```
bash bootstrap.sh                              # installs Terraform
cp terraform.tfvars.example terraform.tfvars   # then set node_ip to this machine's address
terraform init
terraform apply
kubectl get nodes
```

Run Terraform as a normal user with passwordless sudo, or as root. The install stops if `node_ip` is not an address of
this machine.

`terraform destroy` removes the cluster. It keeps the utilities, the data in the local storage path and the data on the NFS server.

## Settings

All settings are listed in `terraform.tfvars.example`. Leaving one out, commented or `""` means the default or the
latest version.

**Unpinned versions move.** With no version set, a later `terraform apply` upgrades that component if a newer one has
been released. The plan shows it first. To freeze a working cluster, copy the values from `terraform output versions`
into `terraform.tfvars`.

**Upgrade the utilities:** `terraform apply -replace=terraform_data.tools`

**Changes that rebuild the cluster (and lose its data):** `node_ip`, `cluster_cidr`, `service_cidr`.

## Web addresses

| Address | When |
|---|---|
| `https://grafana.<node_ip>.nip.io` | `kubepromstack = true` |
| `https://auth.<node_ip>.nip.io` | `authelia = true` |

`nip.io` is a public DNS service that resolves these names to the IP inside them, so there is nothing to set up. Some
routers block public names that point to private addresses ("DNS rebinding protection"); allow `nip.io` there if a name
does not resolve. Both certificates come from the `selfsigned` issuer, so browsers show a warning the first time.

## Login portal (Authelia)

`authelia = true` installs [Authelia](https://www.authelia.com/) with one user, `operator` (`authelia_user`). Show its password with:

```
terraform output -raw authelia_password; echo
```

The `echo` adds a line break; without it your shell prompt sticks to the end of the password. Three wrong passwords lock
the user for five minutes.

**Grafana:** with `kubepromstack = true` as well, Grafana's login page gets a "Sign in with Authelia" button, and the
user becomes a Grafana admin. Grafana's own `admin` account keeps working.

**Put a login in front of any app:** give its Ingress a host under `<node_ip>.nip.io`, TLS, and this annotation:

```yaml
traefik.ingress.kubernetes.io/router.middlewares: traefik-redirect-https@kubernetescrd,authelia-forward-auth@kubernetescrd
```

**Two-factor:** set `authelia_policy = "two_factor"`. No mail server is configured, so the one-time code needed to
register a device is written to a file:

```
kubectl -n authelia exec deploy/authelia -- cat /config/notification.txt
```

- Setting `authelia = false` deletes the registered two-factor devices.
- The Authelia chart is still in beta, and its authors plan to drop the file and SQLite storage used here. Pin
  `authelia_chart_version` if you want no surprises.

## How ingress gets the host's IP

Traefik is a normal `LoadBalancer` Service with `loadBalancerClass: io.cilium/node`. Cilium's Node IPAM assigns it the
node's own address, so no extra IP is needed. Nothing appears as listening on 80/443 in `ss`, because eBPF handles the traffic.

## Kubeconfig

The context is merged into `~/.kube/config` and made current; other clusters in that file are left alone, and destroy
removes only this one. If your `KUBECONFIG` variable points elsewhere, set `kubeconfig_path` to match.
A standalone copy is in `generated/<cluster_name>/kubeconfig.yaml`.

On the node: `sudo k9s --kubeconfig /etc/rancher/rke2/rke2.yaml`

## Good to know

- **Secrets:** the Terraform state holds the cluster's CA keys, an admin credential, the Authelia secrets and the Cloudflare token.
  `terraform.tfvars` and `generated/` are sensitive too. All are in `.gitignore`, but a synced folder such as
  OneDrive will still upload them.
- **Grafana password** (user `admin`):
  `kubectl -n monitoring get secret kube-prometheus-stack-grafana -o jsonpath="{.data.admin-password}"`, then base64-decode it.
- **Node gone before `terraform destroy`?** There is nothing left to uninstall. Delete the state files if you kept
  a copy, and do not run `terraform destroy` with them on another machine.
