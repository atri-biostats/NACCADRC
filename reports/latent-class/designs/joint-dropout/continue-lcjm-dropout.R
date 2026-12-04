# Continue a finished lcjm_dropout.stan run ----
#
# CmdStan cannot resume a run, so each chain restarts from its last draw with
# the step size and diagonal inverse metric it adapted, adaptation off and no
# warmup: the new draws extend the old chains. Uses the latest CSV set in
# fits/csv_<link>_<sample>/ (so a continuation can itself be continued).
#
# Run from reports/latent-class/designs/joint-dropout/:
#   Rscript continue-lcjm-dropout.R <link> <sample> <sampling> [threads_per_chain]
#   Rscript continue-lcjm-dropout.R re sub --check    # 2 iterations, nothing saved
# e.g.
#   nohup Rscript continue-lcjm-dropout.R re sub 3000 1 > fits/re_sub_cont.log 2>&1 &
#
# Writes fits/lcjm_<link>_<sample>_cont<n>.RDS (n = 1, 2, ...) with the old and
# new draws of the model parameters combined along iterations (summary, draws),
# the summary of the new draws alone (summary_new), class_prob averaged over
# all draws, diagnostics and time of the new run. log_lik is not kept (the
# original fits/lcjm_<link>_<sample>.RDS has it for the first draws).

suppressMessages({
  library(cmdstanr)
  library(posterior)
})
args <- commandArgs(trailingOnly = TRUE)
check_only <- "--check" %in% args
args <- setdiff(args, "--check")
link <- args[1]
sample <- args[2]
sampling <- if (check_only) 2L else as.integer(args[3])
threads <- if (length(args) >= 4) as.integer(args[4]) else 1L
source("link-data.R")
stopifnot(link %in% links, sample %in% c("sub", "full", "sub_plus1", "full_plus1"))

standata <- link_data(readRDS(file.path("data", sprintf("standata_%s.RDS", sample))), link, sample)
csv_dir <- file.path("fits", sprintf("csv_%s_%s", link, sample))

# latest CSV set, ordered by chain
csv <- list.files(csv_dir, pattern = "^lcjm_dropout-[0-9]+-[0-9]+-.*\\.csv$", full.names = TRUE)
stamp <- sub("^lcjm_dropout-([0-9]+)-.*", "\\1", basename(csv))
csv <- csv[stamp == max(stamp)]
csv <- csv[order(as.integer(sub("^lcjm_dropout-[0-9]+-([0-9]+)-.*", "\\1", basename(csv))))]
chains <- length(csv)

# parameter dimensions (as declared in lcjm_dropout.stan)
with(standata, dims <<- list(theta = c(J, K, Q), beta_x = c(P, J), gamma = c(P_pi, K - 1),
  sigma_y = J, sd_int = J, sd_slp = S, rho = S,
  z = c(N, sum(sampled == 1) + sum(sampled == 1 & slope_index > 0)),   # intercept (+ slope) per sampled outcome
  log_lambda = K, log_rho = K, beta_w = P_w, alpha = A))
dims <- dims[sapply(dims, prod) > 0]   # no z (or alpha) when every random effect is integrated out

# Last draw, step size and inverse metric of one chain, from the CSV header
# (first lines) and tail only, without reading the draws.
read_chain_end <- function(file) {
  head_lines <- system2("head", c("-n", "80", shQuote(file)), stdout = TRUE)
  tail_lines <- system2("tail", c("-n", "20", shQuote(file)), stdout = TRUE)
  cols <- strsplit(head_lines[!startsWith(head_lines, "#")][1], ",")[[1]]
  step <- as.numeric(sub("^# Step size = ", "", grep("^# Step size = ", head_lines, value = TRUE)))
  metric_line <- head_lines[grep("^# Diagonal elements of inverse mass matrix", head_lines) + 1]
  inv_metric <- as.numeric(strsplit(sub("^# ", "", metric_line), ", ")[[1]])
  last <- as.numeric(strsplit(tail(tail_lines[!startsWith(tail_lines, "#")], 1), ",")[[1]])
  names(last) <- cols
  init <- lapply(names(dims), function(p) {
    d <- dims[[p]]
    nm <- grep(paste0("^", p, "\\."), cols, value = TRUE)
    if (length(d) == 1) return(unname(last[paste0(p, ".", seq_len(d))]))
    idx <- do.call(rbind, lapply(strsplit(sub(paste0("^", p, "\\."), "", nm), ".", fixed = TRUE), as.integer))
    a <- array(NA_real_, d)
    a[idx] <- last[nm]
    a
  })
  names(init) <- names(dims)
  stopifnot(!anyNA(unlist(init)), length(step) == 1, length(inv_metric) > 0)
  list(init = init, step = step, inv_metric = inv_metric, lp = last[["lp__"]])
}
ends <- lapply(csv, read_chain_end)

mod <- cmdstan_model("lcjm_dropout.stan", cpp_options = list(stan_threads = TRUE))
out_dir <- if (check_only) tempfile("check_") else csv_dir
dir.create(out_dir, showWarnings = FALSE)
message(sprintf("Continuing link = %s, %s from %s (%d chains); step sizes %s; %d sampling iterations; started %s",
  link, sample, basename(dirname(csv[1])), chains,
  paste(signif(sapply(ends, `[[`, "step"), 3), collapse = ", "), sampling, format(Sys.time())))
fit <- mod$sample(
  data = standata, init = lapply(ends, `[[`, "init"), chains = chains, parallel_chains = chains,
  threads_per_chain = threads, iter_warmup = 0, iter_sampling = sampling, adapt_engaged = FALSE,
  step_size = sapply(ends, `[[`, "step"), inv_metric = lapply(ends, `[[`, "inv_metric"),
  metric = "diag_e", seed = 20261110 + as.integer(substr(max(stamp), 9, 12)),
  refresh = if (check_only) 1 else 25, output_dir = out_dir)

if (check_only) {
  lp_new <- fit$draws("lp__", format = "draws_matrix")
  print(data.frame(chain = seq_len(chains), lp_last_old = sapply(ends, `[[`, "lp"),
    lp_new_1 = as.vector(lp_new[seq(1, by = sampling, length.out = chains)]),
    step_old = sapply(ends, `[[`, "step"),
    step_new = as.vector(fit$sampler_diagnostics(format = "draws_matrix")[seq(1, by = sampling, length.out = chains), "stepsize__"])))
  quit(save = "no")
}

pars <- link_pars(link)
prev_files <- list.files("fits", pattern = sprintf("^lcjm_%s_%s(_cont[0-9]+)?\\.RDS$", link, sample), full.names = TRUE)
n_cont <- sum(grepl("_cont[0-9]+\\.RDS$", prev_files))
prev <- readRDS(if (n_cont == 0) file.path("fits", sprintf("lcjm_%s_%s.RDS", link, sample)) else
  file.path("fits", sprintf("lcjm_%s_%s_cont%d.RDS", link, sample, n_cont)))
dr_new <- fit$draws(pars, format = "draws_array")
dr <- bind_draws(prev$draws, dr_new, along = "iteration")
cp <- fit$draws("class_prob", format = "draws_matrix")
n_prev <- niterations(prev$draws)
class_prob <- (prev$class_prob * n_prev + matrix(colMeans(cp), ncol = standata$K) * sampling) / (n_prev + sampling)
res <- list(
  link = link, sample = sample, ids = prev$ids,
  summary = summarise_draws(dr),
  summary_new = summarise_draws(dr_new),
  draws = dr,
  class_prob = class_prob,
  diagnostics = fit$diagnostic_summary(),
  time = fit$time())
out <- file.path("fits", sprintf("lcjm_%s_%s_cont%d.RDS", link, sample, n_cont + 1))
saveRDS(res, out)
print(res$diagnostics)
print(res$summary[!grepl("^theta|^gamma", res$summary$variable), ], n = 60)
message(sprintf("%d + %d iterations per chain; saved %s; finished %s", n_prev, sampling, out, format(Sys.time())))
