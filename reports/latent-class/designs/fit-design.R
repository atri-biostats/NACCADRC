# Fit one mpjlcmm design (designs/design-helpers.R) at K classes.
#
# Run from reports/latent-class/:
#   Rscript designs/fit-design.R <design> <K> [--searches=0] [--seed=ns2-cur-apoe] [--cores=11] [--check]
#     [--restart] [--from-K=3 --map=1,2,1,3]
# e.g.
#   nohup Rscript designs/fit-design.R ns2-cur-ageint 3 > designs/fits/ns2-cur-ageint_K3.log 2>&1 &
#   nohup Rscript designs/fit-design.R ns2-cur-age-uds 3 --seed=ns2-cur-age > designs/fits/ns2-cur-age-uds_K3.log 2>&1 &
#   nohup Rscript designs/fit-design.R ns2-cur-age-udsc-nwg 3 --seed=ns2-cur-age-uds > designs/fits/ns2-cur-age-udsc-nwg_K3.log 2>&1 &
#   nohup Rscript designs/fit-design.R ns2-cur-age-udsc-nwg-bm 3 --seed=ns2-cur-age-udsc-nwg > designs/fits/ns2-cur-age-udsc-nwg-bm_K3.log 2>&1 &
#   nohup Rscript designs/fit-design.R ns2-cur-age-udsc-nwg-bm-te 3 --seed=ns2-cur-age-udsc-nwg-bm > designs/fits/ns2-cur-age-udsc-nwg-bm-te_K3.log 2>&1 &
#   nohup Rscript designs/fit-design.R ns2-cur-age-udsc-nwg-bm-te2-teh 3 --seed=ns2-cur-age-udsc-nwg-bm-te2 > designs/fits/ns2-cur-age-udsc-nwg-bm-te2-teh_K3.log 2>&1 &
#
# Steps:
# 1. K = 1 per-outcome and joint fits for the design's shape and random
#    effects (a few minutes; cached under designs/fits/k1/, shared by
#    designs that differ only in membership).
# 2. Seeded run: full optimization started from the K-class fit of the
#    --seed design (default: the current analysis), mapped onto this design
#    by seed_values(). Class k keeps its identity, so the result is directly
#    comparable with the seed fit. Saved as designs/fits/<design>_K<K>_seeded.RDS.
# 3. --searches=n: n independent 11-start random searches (lcmm::gridsearch()
#    + full optimization, as in fit-all.R; hours each), saved as
#    _run<r>.RDS. Use for designs that are candidates for the final model,
#    to check the seeded run did not stay in the seed's local optimum.
# The best converged run is saved as designs/fits/<design>_K<K>.RDS. Rerunning
# skips parts already saved.
# --check builds the starting values, evaluates the log-likelihood at them
# without optimizing, and exits.
# --seed-file=path: seed from this fit file of the --seed design (same K)
# instead of its converged fit, e.g. an _unconverged.RDS.
# --restart continues an unconverged seeded run from its last estimates
# (_seeded_unconverged.RDS) for up to 200 more iterations.
# --from-K=k --map=a,b,...: instead of the seeded run, start from this
# design's converged K = k fit, new class i copying old class map[i]
# (seed_values_K(): a class listed twice is split, one left out is dropped).
# Saved as _fromK<k>-map<abc..>.RDS; several maps can be run and the best
# converged one is kept. --restart and --check apply to it as well. e.g.
#   nohup Rscript designs/fit-design.R ns2-cur-age-udsc-nwg-bm-te2-teh 4 --from-K=3 --map=1,2,2,3 > designs/fits/ns2-cur-age-udsc-nwg-bm-te2-teh_K4_fromK3-map1223.log 2>&1 &
# --fix-u22=Z1,Z5: for these outcomes (random intercept + age slope), fix the
# Cholesky element u22 of the random-effect covariance (the slope variation
# independent of the intercept) at 1e-6 with posfix: each person's deviation
# is then one random effect scaled by (1 + r * age_c). Both K = 3 fits put
# u22 on this boundary, which leaves the Hessian singular. mpjlcmm converts
# B to Cholesky factors with chol() and applies posfix to those, so B gets
# v3 = v2^2 / v1 + 1e-12. Run parts get a "-u22" suffix
# (e.g. _seeded-u22.RDS). e.g.
#   LC_FITS=fits-ftp nohup Rscript designs/fit-design.R ns2-cur-age-udsc-nwg-bm-te2-teh 3 \
#     --seed=ns2-cur-age-udsc-nwg-bm-te2-teh --seed-file=designs/fits-ftp/ns2-cur-age-udsc-nwg-bm-te2-teh_K3_seeded_unconverged.RDS \
#     --fix-u22=Z1,Z5 --cores=6 > designs/fits-ftp/ns2-cur-age-udsc-nwg-bm-te2-teh_K3_u22.log 2>&1 &

args <- commandArgs(trailingOnly = TRUE)
opt <- function(name, default) {
  hit <- grep(paste0("^--", name, "="), args, value = TRUE)
  if (length(hit)) sub(paste0("^--", name, "="), "", hit[1]) else default
}
design_id <- args[1]
K <- as.integer(args[2])
n_searches <- as.integer(opt("searches", 0))
seed_from <- opt("seed", "ns2-cur-apoe")
n_cores <- as.integer(opt("cores", 11))
check_only <- "--check" %in% args
restart <- "--restart" %in% args
from_K <- as.integer(opt("from-K", NA))
map_K <- as.integer(strsplit(opt("map", ""), ",")[[1]])
fix_u22 <- strsplit(opt("fix-u22", ""), ",")[[1]]
stopifnot(is.na(from_K) || length(map_K) == K)
stopifnot(K >= 2, design_id != "ns2-cur-apoe" || n_searches == 0)

# shared helper code from the qmd, up to but not including the stage 1 fits
qmd_r <- tempfile(fileext = ".R")
invisible(knitr::purl("lcmm-clariti-model-comparison.qmd", output = qmd_r, quiet = TRUE))
code <- readLines(qmd_r)
code <- code[seq_len(grep("stage1-fit", code)[1] - 1)]
eval(parse(text = code))
source(file.path("designs", "design-helpers.R"))
wide_qz <- add_membership_columns(wide_qz)
wide_qz <- add_uds_column(wide_qz, ddl_qz)
dir.create(design_dir, showWarnings = FALSE, recursive = TRUE)

d <- parse_design(design_id)
stopifnot("-bm designs: no random searches (gridsearch() workers use the unpatched lcmm::mpjlcmm)" =
  !d$bm || n_searches == 0)
d_seed <- parse_design(seed_from)
outcome_specs <- design_outcome_specs(d)
message(sprintf("Design %s, K = %d; started %s", d$id, K, format(Sys.time())))
message("Membership: ", deparse(d$classmb))
message("Sub-models:\n  ", paste(outcome_specs$fixed, "| random", outcome_specs$random, collapse = "\n  "))

m1 <- load_m1_design(d)
assign("m1", m1, envir = globalenv())
templates <- make_templates(K, m1)
longitudinal <- as.call(c(as.name("list"), lapply(templates, as.name)))

# 2. seeded run (or, with --from-K, a run started from this design at another K)
run_part <- if (is.na(from_K)) "seeded" else sprintf("fromK%d-map%s", from_K, paste(map_K, collapse = ""))
if (length(fix_u22)) run_part <- paste0(run_part, "-u22")
if (is.na(from_K)) {
  seed_path <- opt("seed-file", design_fit_path(seed_from, K))   # --seed-file: e.g. an unconverged fit
  stopifnot("Seed fit not found" = file.exists(seed_path))
  B <- seed_values(readRDS(seed_path), d_seed, d, K, templates)
} else {
  seed_path <- design_fit_path(d$id, from_K)
  stopifnot("K = from-K fit of this design not found" = file.exists(seed_path))
  B <- seed_values_K(readRDS(seed_path), map_K, d$classmb, templates)
}
message(sprintf("Starting values from %s (%d parameters)", seed_path, length(B)))
if (restart) {
  start_path <- sub("\\.RDS$", "_unconverged.RDS", design_fit_path(d$id, K, run_part))
  stopifnot("No unconverged seeded run to restart" = file.exists(start_path))
  B <- unname(readRDS(start_path)$best)
  message(sprintf("Restarting from %s (%d parameters)", start_path, length(B)))
}

posfix <- NULL
if (length(fix_u22)) {
  stopifnot("--fix-u22: unknown outcome" = all(fix_u22 %in% outcome_specs$y))
  # parameter layout as in seed_values(): membership, then each template's
  # parameters without its own membership intercepts
  tmpl_names <- map(templates, function(t) { tm <- get(t, envir = globalenv()); names(tm$best)[-seq_len(tm$N[1])] })
  offset <- length(B) - sum(lengths(tmpl_names)) + c(0, cumsum(lengths(tmpl_names)))
  for (y in fix_u22) {
    j <- match(y, outcome_specs$y)
    stopifnot("--fix-u22: outcome has no random slope" = "varcov 3" %in% tmpl_names[[j]])
    p <- offset[j] + match(c("varcov 1", "varcov 2", "varcov 3"), tmpl_names[[j]])
    B[p[3]] <- B[p[2]]^2 / B[p[1]] + 1e-6^2
    posfix <- c(posfix, p[3])
  }
  message(sprintf("Fixing u22 = 1e-6 for %s (parameters %s)", paste(fix_u22, collapse = ", "),
    paste(posfix, collapse = ", ")))
}

if (check_only) {
  fit0 <- eval(bquote(mpjlcmm(longitudinal = .(longitudinal), subject = "id", ng = .(K),
    classmb = .(d$classmb), data = wide_qz, B = .(B), maxiter = 0, posfix = .(posfix), verbose = FALSE)))
  message(sprintf("Log-likelihood at the starting values: %.2f (seed fit: %.2f)",
    fit0$loglik, readRDS(seed_path)$loglik))
  quit(save = "no")
}

seeded_path <- design_fit_path(d$id, K, run_part)
if (!file.exists(seeded_path)) {
  started <- Sys.time()
  fit <- eval(bquote(mpjlcmm(longitudinal = .(longitudinal), subject = "id", ng = .(K),
    classmb = .(d$classmb), data = wide_qz, B = .(B), maxiter = 200, posfix = .(posfix),
    nproc = .(n_cores), verbose = TRUE)))
  check_converged(fit, basename(seeded_path),
    unconverged_path = sub("\\.RDS$", "_unconverged.RDS", seeded_path))
  saveRDS(fit, seeded_path)
  message(sprintf("Seeded run finished in %s: log-likelihood %.2f",
    format(round(Sys.time() - started, 1)), fit$loglik))
}

# 3. random searches
if (n_searches > 0) {
  j1 <- load_j1_design(d, m1)
  for (r in seq_len(n_searches)) {
    run_path <- design_fit_path(d$id, K, paste0("run", r))
    if (file.exists(run_path)) next
    set.seed(20260101 + r)
    started <- Sys.time()
    fit_r <- tryCatch({
      search <- eval(bquote(gridsearch(rep = 11, maxiter = 30, minit = j1, cl = .(n_cores),
        mpjlcmm(longitudinal = .(longitudinal), subject = "id", ng = .(K),
          classmb = .(d$classmb), data = wide_qz, maxiter = 1, verbose = FALSE))))
      message("Search ", r, " done (best log-likelihood after 30 iterations: ",
        round(search$loglik, 1), "); full optimization")
      f <- eval(bquote(mpjlcmm(longitudinal = .(longitudinal), subject = "id", ng = .(K),
        classmb = .(d$classmb), data = wide_qz, B = .(search$best), maxiter = 200,
        nproc = .(n_cores), verbose = TRUE)))
      check_converged(f, basename(run_path),
        unconverged_path = sub("\\.RDS$", "_unconverged.RDS", run_path))
    }, error = function(e) { message(conditionMessage(e)); NULL })
    if (!is.null(fit_r)) {
      saveRDS(fit_r, run_path)
      message(sprintf("Search %d finished in %s: log-likelihood %.2f", r,
        format(round(Sys.time() - started, 1)), fit_r$loglik))
    }
  }
}

# best converged run
parts <- c(design_fit_path(d$id, K, "seeded"), design_fit_path(d$id, K, paste0("run", seq_len(max(n_searches, 0)))),
  list.files(design_dir, sprintf("^%s_K%d_fromK\\d+-map\\d+\\.RDS$", d$id, K), full.names = TRUE),
  list.files(design_dir, sprintf("^%s_K%d_(seeded|fromK\\d+-map\\d+)-u22\\.RDS$", d$id, K), full.names = TRUE))
parts <- parts[file.exists(parts)]
stopifnot("No converged run" = length(parts) > 0)
fits <- map(parts, readRDS)
ll <- map_dbl(fits, "loglik")
best <- fits[[which.max(ll)]]
saveRDS(best, design_fit_path(d$id, K))
message("Runs:\n", paste(sprintf("  %s: log-likelihood %.2f", basename(parts), ll), collapse = "\n"))
n_free <- length(best$best) - length(best$call$posfix)
message(sprintf("Best: %s; %d free parameters, BIC %.1f", basename(parts[which.max(ll)]),
  n_free, -2 * best$loglik + n_free * log(best$ns)))
print(table(class = best$pprob$class))
