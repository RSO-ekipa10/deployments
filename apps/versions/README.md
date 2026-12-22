One file per service, written by its pipeline: `revision` is the commit whose chart runs, `parameters` are the values the
pipeline gives it (the image by digest, the addresses that depend on the public host). Not changed by hand: a revert or a
release changes them. No file, no service.
