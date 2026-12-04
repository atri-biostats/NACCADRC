# Seeded fit for one K: full optimization on this folder's data, started from
# the estimates of the same K in ../latent-class (pooled ICV adjustment).
# Random-start searches can miss the best solution; in this folder, the
# first K = 3 search converged to a solution 234 log-likelihood points worse
# than the old K = 3 estimates evaluated on the new data without any
# optimization.
#
# Saves fits/mpjlcmm_K<K>_seeded.RDS. If it converges with a higher
# log-likelihood than the current fits/mpjlcmm_K<K>.RDS (best of the random
# searches), that file is replaced by the seeded fit (the previous best is
# kept as fits/mpjlcmm_K<K>_searchbest.RDS). If the searches have not
# finished yet, rerun after they do and only the comparison is repeated.
#
# Run from reports/latent-class/, for example after fit-all.R has
# finished K = 3:
#   nohup Rscript fit-seeded.R 3 > fits/fit-seeded-K3.log 2>&1 &

args <- commandArgs(trailingOnly = TRUE)
K <- as.integer(args[1])
n_cores <- if (length(args) > 1) as.integer(args[2]) else 11
old_path <- file.path("..", "latent-class", "fits",
  if (K == 4) "mpjlcmm_K4_run1.RDS" else sprintf("mpjlcmm_K%d.RDS", K))
stopifnot(K >= 2, file.exists(old_path))

# helper code from the qmd, up to but not including the stage 1 fits
qmd_r <- tempfile(fileext = ".R")
invisible(knitr::purl("lcmm-clariti-model-comparison.qmd", output = qmd_r, quiet = TRUE))
code <- readLines(qmd_r)
code <- code[seq_len(grep("stage1-fit", code)[1] - 1)]
eval(parse(text = code))

seeded_path <- file.path("fits", sprintf("mpjlcmm_K%d_seeded.RDS", K))
if (!file.exists(seeded_path)) {
  old <- readRDS(old_path)
  m1 <- load_m1()
  assign("m1", m1, envir = globalenv())
  longitudinal <- as.call(c(as.name("list"), lapply(make_templates(K, m1), as.name)))
  message("K = ", K, ": seeded optimization from ", old_path, "; started ", format(Sys.time()))
  fit <- eval(bquote(mpjlcmm(longitudinal = .(longitudinal), subject = "id",
    ng = .(K), classmb = ~ APOE_group, data = wide_qz, B = .(old$best),
    maxiter = 200, nproc = .(n_cores), verbose = TRUE)))
  check_converged(fit, basename(seeded_path),
    unconverged_path = sub("\\.RDS$", "_unconverged.RDS", seeded_path))
  saveRDS(fit, seeded_path)
}
seeded <- readRDS(seeded_path)
message(sprintf("Seeded fit: conv = %d, log-likelihood = %.2f", seeded$conv, seeded$loglik))

final_path <- file.path("fits", sprintf("mpjlcmm_K%d.RDS", K))
if (!file.exists(final_path)) {
  message("Searches for K = ", K, " not finished; rerun this script afterwards to compare.")
} else {
  best <- readRDS(final_path)
  message(sprintf("Best random search: log-likelihood = %.2f", best$loglik))
  if (seeded$loglik > best$loglik + 0.01) {
    file.copy(final_path, file.path("fits", sprintf("mpjlcmm_K%d_searchbest.RDS", K)),
      overwrite = TRUE)
    saveRDS(seeded, final_path)
    message("Seeded fit is better by ", round(seeded$loglik - best$loglik, 2),
      "; it replaces ", final_path)
  } else {
    message("Random search is as good or better; ", final_path, " unchanged.")
  }
}
