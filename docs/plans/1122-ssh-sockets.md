# SSH connection sharing on fresh installs (#1122)

**Hypothesis**. Managing the directory named by ControlPath will eliminate SSH socket bind failures caused by a missing parent directory. Doctor can restore the same private directory after removal or permission drift.

**Measurement**. Hosted Bats runs check the chezmoi target list, the installed directory after a fresh install, and doctor repair. Run `heavy-run make lint` locally.

**Success**. The install and repair cases both leave a directory with mode 0700. The target list includes `.ssh/sockets`. The expected number of install reports with a missing socket directory is zero.

**Pivot**. If either case fails, review the source mapping and repair command. If managing the directory proves infeasible, test a ControlPath directly under the private SSH directory.

**Anchor**. OpenSSH recommends storing the control socket in a directory that other users cannot write to. [OpenSSH ssh_config(5), ControlPath](https://man.openbsd.org/ssh_config.5#ControlPath)
