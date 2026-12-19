# etc.sh

One bash script. It copies a directory of config files onto a machine root, and back.

The directory is a slice of that root, one directory per machine:

    conf/cpark/etc/fstab   <->   /etc/fstab

```
etc.sh [-r root] -d|-l dir
```

- `-d` copies `dir` onto the root (default `/`). Needs root. Creates missing paths.
- `-l` copies the root back into `dir`, then writes `dir/owners.txt` (mode and owner).

Both print only the relative paths whose content changed. The same bytes are left in place. `-d` still fixes the owner and mode on an unchanged file.

Symlinks are compared and copied as links, not as the file they point at. `owners.txt` is one line per file:

```
644 root:root etc/fstab
```

A file that is not on the machine yet keeps its old line. `-d` skips a file that has no line. Empty directories are not tracked. Files removed from `dir` are not deleted on the machine.

Requires bash and coreutils (`find`, `stat`, `cmp`, `install`). No build step.
