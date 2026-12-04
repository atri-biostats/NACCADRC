# Fit K = 1 to 5 with the settings in spec_grid (two or three 11-start searches per
# K >= 2, each with the parallel final optimization). Models already cached
# in fits/ are loaded, not refit, so this can be restarted after an
# interruption. K = 1 is a single fit (the five per-outcome hlme() models,
# then their joint mpjlcmm() fit).
#
# Run from reports/latent-class/:
#   nohup Rscript fit-all.R > fits/fit-all.log 2>&1 &
# Watch progress:
#   tail -f fits/fit-all.log

n_cores <- 11

# helper code from the qmd, up to but not including the stage 1 fits
qmd_r <- tempfile(fileext = ".R")
knitr::purl("lcmm-clariti-model-comparison.qmd", output = qmd_r, quiet = TRUE)
code <- readLines(qmd_r)
code <- code[seq_len(grep("stage1-fit", code)[1] - 1)]
eval(parse(text = code))
dir.create("fits", showWarnings = FALSE)

for (r in seq_len(nrow(spec_grid))) {
  spec <- spec_grid[r, ]
  started <- Sys.time()
  message(sprintf("==== K = %d: %s; started %s", spec$K,
    if (spec$K == 1) "single fit" else
      sprintf("%d runs of %d starts on %d cores", spec$n_runs, spec$n_starts, n_cores),
    format(started)))
  fit <- tryCatch(
    fit_or_load_mpjlcmm(spec$model_id, K = spec$K, n_starts = spec$n_starts,
      n_runs = spec$n_runs, n_cores = n_cores),
    error = function(e) { message("K = ", spec$K, " failed: ", conditionMessage(e)); NULL })
  if (is.null(fit)) next
  message(sprintf("==== K = %d finished in %s: conv = %d, log-likelihood = %.2f, BIC = %.1f",
    spec$K, format(round(Sys.time() - started, 1)), fit$conv, fit$loglik,
    -2 * fit$loglik + length(fit$best) * log(fit$ns)))
  if (spec$K > 1) {
    print(table(class = fit$pprob$class))
    print(run_agreement(spec$model_id, spec$K, spec$n_runs), width = 150)
  }
}
