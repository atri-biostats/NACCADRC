# Evaluate an mpjlcmm design at the estimates printed in a verbose fit log
# (last complete iteration), without optimizing (maxiter = 0). Use when a run
# was stopped before it finished, e.g. stalled with a non-positive-definite
# Hessian. Writes model-level diagnostics only (no participant data).
#
# Run from reports/latent-class/:
#   LC_FITS=fits-ftp Rscript designs/eval-from-log.R <design> <K> <log> [--cores=6]
#
# Saves
#   designs/<LC_FITS>/<design>_K<K>_seeded_unconverged.RDS  (usable by --restart;
#     $from_log records the log and iteration)
#   designs/<LC_FITS>/<design>_K<K>_fromlog.txt             (diagnostics)

args <- commandArgs(trailingOnly = TRUE)
design_id <- args[1]
K <- as.integer(args[2])
log_path <- args[3]
n_cores <- as.integer(sub("^--cores=", "", c(grep("^--cores=", args, value = TRUE), "--cores=6")[1]))

# last complete parameter block in the log
lines <- readLines(log_path)
it_at <- grep("^-+ iteration +[0-9]+ -+$", lines)
read_block <- function(i) {
  end <- if (i < length(it_at)) it_at[i + 1] - 1 else length(lines)
  blk <- grep("^parameter[0-9]+ ", lines[it_at[i]:end], value = TRUE)
  setNames(as.numeric(sub("^parameter[0-9]+ +", "", blk)),
    as.integer(sub("^parameter([0-9]+) .*", "\\1", blk)))
}
B <- read_block(length(it_at))
iter <- as.integer(gsub("\\D", "", lines[it_at[length(it_at)]]))
ll_log <- as.numeric(sub("Function value +", "", lines[it_at[length(it_at)] + 1]))

# same setup as fit-design.R
qmd_r <- tempfile(fileext = ".R")
invisible(knitr::purl("lcmm-clariti-model-comparison.qmd", output = qmd_r, quiet = TRUE))
code <- readLines(qmd_r)
code <- code[seq_len(grep("stage1-fit", code)[1] - 1)]
eval(parse(text = code))
source(file.path("designs", "design-helpers.R"))
wide_qz <- add_membership_columns(wide_qz)
wide_qz <- add_uds_column(wide_qz, ddl_qz)

d <- parse_design(design_id)
outcome_specs <- design_outcome_specs(d)
m1 <- load_m1_design(d)
assign("m1", m1, envir = globalenv())
templates <- make_templates(K, m1)
longitudinal <- as.call(c(as.name("list"), lapply(templates, as.name)))

# complete block and right length?
stopifnot(identical(as.integer(names(B)), seq_along(B)))
B <- unname(B)
# The verbose log prints random-effect parameters as Cholesky factors; B =
# expects variances/covariances. Layout as in seed_values(): membership
# parameters, then each outcome template's parameters without its own
# membership intercepts; a "varcov 1" name starts a new block.
tmpl_names <- unlist(lapply(templates, function(t) {
  tm <- get(t, envir = globalenv()); names(tm$best)[-seq_len(tm$N[1])] }))
n_memb <- length(B) - length(tmpl_names)
stopifnot(n_memb > 0)
vc_at <- n_memb + grep("^varcov ", tmpl_names)
blocks <- split(vc_at, cumsum(tmpl_names[vc_at - n_memb] == "varcov 1"))
chol_B <- B
B[vc_at] <- unlist(lapply(blocks, function(ix) {
  u <- chol_B[ix]
  q <- (sqrt(8 * length(u) + 1) - 1) / 2
  U <- matrix(0, q, q); U[upper.tri(U, diag = TRUE)] <- u
  v <- crossprod(U); v[upper.tri(v, diag = TRUE)]
}))
fit0 <- eval(bquote(mpjlcmm(longitudinal = .(longitudinal), subject = "id", ng = .(K),
  classmb = .(d$classmb), data = wide_qz, B = .(B), maxiter = 0, nproc = .(n_cores),
  verbose = FALSE)))
stopifnot(length(fit0$best) == length(B))
fit0$from_log <- list(log = basename(log_path), iteration = iter, loglik_log = ll_log)
saveRDS(fit0, design_fit_path(d$id, K, "seeded_unconverged"))

# diagnostics (model-level only)
out <- sub("\\.RDS$", "_fromlog.txt", design_fit_path(d$id, K))
sink(out); on.exit(sink())
cat(sprintf("Design %s, K = %d; estimates from %s, iteration %d\n", d$id, K, basename(log_path), iter))
cat(sprintf("Log-likelihood: log %.2f, re-evaluated %.2f; %d parameters; conv = %s\n",
  ll_log, fit0$loglik, length(fit0$best), fit0$conv))
cat(sprintf("BIC %.1f\n\n", -2 * fit0$loglik + length(fit0$best) * log(fit0$ns)))

cat("## Class sizes (modal class)\n")
print(table(class = fit0$pprob$class))
cat("\n## Mean posterior probability by modal class\n")
pp <- as.matrix(fit0$pprob[, paste0("probYT", seq_len(K))])
print(round(sapply(seq_len(K), function(k) colMeans(pp[fit0$pprob$class == k, , drop = FALSE])), 3))

cat("\n## All parameters (estimate; value as printed in the log, i.e. Cholesky factors for varcov)\n")
cat(sprintf("%3d %-30s %10.5f %10.5f\n", seq_along(B), names(fit0$best), fit0$best, chol_B), sep = "")

cat("\n## Hessian / variance of the estimates\n")
V <- fit0$V
if (is.null(V) || all(V == 0) || anyNA(V)) {
  cat("V not available at maxiter = 0\n")
} else {
  np <- length(fit0$best)
  M <- matrix(0, np, np); M[upper.tri(M, diag = TRUE)] <- V; M <- M + t(M) - diag(diag(M))
  ev <- eigen(M, symmetric = TRUE)
  cat("Smallest eigenvalues of V:", signif(tail(ev$values, 5), 3), "\n")
  cat("Largest eigenvalues of V:", signif(head(ev$values, 5), 3), "\n")
  cat("Negative or zero variances:", sum(diag(M) <= 0), "\n")
  load <- ev$vectors[, np]
  top <- order(-abs(load))[1:8]
  cat("Parameters loading on the smallest eigenvalue:\n")
  print(data.frame(name = names(fit0$best)[top], loading = round(load[top], 3)), row.names = FALSE)
  top <- order(-abs(ev$vectors[, 1]))[1:8]
  cat("Parameters loading on the largest eigenvalue (weakly identified):\n")
  print(data.frame(name = names(fit0$best)[top], loading = round(ev$vectors[top, 1], 3)), row.names = FALSE)
}
