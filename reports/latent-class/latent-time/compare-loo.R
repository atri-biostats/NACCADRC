# Compare lctjm_v2 fits across K with PSIS-LOO (participant-level log
# likelihood, so each participant is left out as a whole) ----
#
# Run from reports/latent-class/latent-time/:
#   Rscript compare-loo.R sub        # every K with a fits/lctjm_K<K>_sub.RDS
#
# All fits for a sample use the same participants (prep-data.R), so their
# LOO estimates are comparable.

suppressMessages({
  library(cmdstanr)
  library(posterior)
  library(loo)
})
sample <- commandArgs(trailingOnly = TRUE)[1]
paths <- list.files("fits", pattern = sprintf("^lctjm_K\\d+_%s\\.RDS$", sample), full.names = TRUE)
Ks <- as.integer(sub(".*_K(\\d+)_.*", "\\1", paths))
ids <- lapply(Ks, function(K) readRDS(file.path("data", sprintf("ids_K%d_%s.RDS", K, sample))))
stopifnot(all(sapply(ids, identical, ids[[1]])))

loos <- setNames(lapply(paths, function(p) {
  fit <- readRDS(p)
  ll <- fit$draws("log_lik", format = "draws_array")
  loo(ll, r_eff = relative_eff(exp(ll)))
}), paste0("K", Ks))

for (nm in names(loos)) {
  message(nm, ": Pareto k > 0.7 for ", sum(pareto_k_values(loos[[nm]]) > 0.7), " participants")
}
print(loo_compare(loos))
print(sapply(loos, function(l) l$estimates[, "Estimate"]))
