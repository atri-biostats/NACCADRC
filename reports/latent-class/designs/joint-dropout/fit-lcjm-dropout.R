# Fit lcjm_dropout.stan ----
#
# Run from reports/latent-class/designs/joint-dropout/ after prep-data.R:
#   Rscript fit-lcjm-dropout.R <link> <sample> [chains] [threads_per_chain] [warmup] [sampling]
#   link:   none   longitudinal + membership only (validation against mpjlcmm)
#           class  + dropout hazard by class
#           re     + dropout hazard also on memory and executive function
#                  random intercepts and slopes
#           none_int, class_int  as none and class with every random effect
#                  integrated out (no z; see link-data.R)
#           re_int  dropout on the current memory and executive function
#                  deviations from the class curve, integrated (main)
#           re_entry_int  on the deviations at entry and the slopes
#           abs_entry_int  on the absolute values at entry (class curve +
#                  covariates + deviation)
#   sample: sub (1,536 participants) or full (8,776); sub_plus1 / full_plus1 for
#           the sensitivity analysis with dropout at last seen + 1 year
#           (Rscript prep-data.R plus1)
# e.g.
#   nohup Rscript fit-lcjm-dropout.R none sub 4 2 500 250 > fits/none_sub.log 2>&1 &
#
# Every draw holds all random effects (N x 8), so the CmdStan CSVs are large
# (full data: about 0.8 GB per 1,000 draws). The CSVs are kept in
# fits/csv_<link>_<sample>/; the saved summary
# fits/lcjm_<link>_<sample>.RDS holds:
#   summary     posterior summary of the model parameters (not z)
#   draws       draws of the model parameters (not z, class_prob, log_lik)
#   class_prob  posterior mean class probabilities per participant
#   log_lik     per-participant log likelihood draws (given the random
#               effects), for model checking
#   diagnostics sampler diagnostics; ids, the participant id per Stan index

suppressMessages({
  library(cmdstanr)
  library(posterior)
})
args <- commandArgs(trailingOnly = TRUE)
link <- args[1]
sample <- args[2]
chains <- if (length(args) >= 3) as.integer(args[3]) else 4
threads <- if (length(args) >= 4) as.integer(args[4]) else 2
warmup <- if (length(args) >= 5) as.integer(args[5]) else 500
sampling <- if (length(args) >= 6) as.integer(args[6]) else 250
source("link-data.R")
stopifnot(link %in% links, sample %in% c("sub", "full", "sub_plus1", "full_plus1"))

standata <- link_data(readRDS(file.path("data", sprintf("standata_%s.RDS", sample))), link, sample)
inits <- link_inits(readRDS(file.path("data", sprintf("inits_%s.RDS", sample)))[seq_len(chains)], link, standata$A)
ids <- readRDS(file.path("data", sprintf("ids_%s.RDS", sample)))

mod <- cmdstan_model("lcjm_dropout.stan", cpp_options = list(stan_threads = TRUE))
dir.create("fits", showWarnings = FALSE)
out_dir <- file.path("fits", sprintf("csv_%s_%s", link, sample))
dir.create(out_dir, showWarnings = FALSE)

message(sprintf("link = %s, %s: N = %d, Nobs = %d, dropout events = %d; %d chains x %d threads; %d warmup + %d sampling; started %s",
  link, sample, standata$N, standata$Nobs, sum(standata$event > 0), chains, threads, warmup, sampling,
  format(Sys.time())))
fit <- mod$sample(
  data = standata, init = inits, chains = chains, parallel_chains = chains,
  threads_per_chain = threads, iter_warmup = warmup, iter_sampling = sampling,
  seed = 20261108, refresh = 25, output_dir = out_dir)

pars <- link_pars(link)
dr <- fit$draws(pars, format = "draws_array")
cp <- fit$draws("class_prob", format = "draws_matrix")
K <- standata$K
class_prob <- matrix(colMeans(cp), ncol = K)
res <- list(
  link = link, sample = sample, ids = ids,
  summary = summarise_draws(dr),
  draws = dr,
  class_prob = class_prob,
  log_lik = fit$draws("log_lik", format = "draws_matrix"),
  diagnostics = fit$diagnostic_summary(),
  time = fit$time())
saveRDS(res, file.path("fits", sprintf("lcjm_%s_%s.RDS", link, sample)))
print(res$diagnostics)
print(res$summary[!grepl("^theta|^gamma", res$summary$variable), ], n = 60)
message("finished ", format(Sys.time()))
