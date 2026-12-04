# Fit lctjm_v2.stan for one K ----
#
# Run from reports/latent-class/latent-time/ after prep-data.R:
#   Rscript fit-lctjm.R K sample [chains] [threads_per_chain] [warmup] [sampling]
# e.g. a development run on the subsample, 4 chains x 2 threads:
#   nohup Rscript fit-lctjm.R 3 sub 4 2 500 500 > fits/K3_sub.log 2>&1 &
# and the full data:
#   nohup caffeinate -i Rscript fit-lctjm.R 3 full 4 3 500 500 > fits/K3_full.log 2>&1 &
#
# Saves the CmdStan CSVs and fits/lctjm_K<K>_<sample>.RDS (the fit object,
# with all draws read in). Chains start at the mpjlcmm K-class solution
# (data/inits_K<K>_<sample>.RDS); check label switching after fitting by
# comparing class-specific parameters across chains (check-fit.R).

suppressMessages(library(cmdstanr))
args <- commandArgs(trailingOnly = TRUE)
K <- as.integer(args[1])
sample <- args[2]
chains <- if (length(args) >= 3) as.integer(args[3]) else 4
threads <- if (length(args) >= 4) as.integer(args[4]) else 2
warmup <- if (length(args) >= 5) as.integer(args[5]) else 500
sampling <- if (length(args) >= 6) as.integer(args[6]) else 500
stopifnot(sample %in% c("sub", "full"))

standata <- readRDS(file.path("data", sprintf("standata_K%d_%s.RDS", K, sample)))
inits <- readRDS(file.path("data", sprintf("inits_K%d_%s.RDS", K, sample)))[seq_len(chains)]

mod <- cmdstan_model("lctjm_v2.stan", cpp_options = list(stan_threads = TRUE))
dir.create("fits", showWarnings = FALSE)
out_dir <- file.path("fits", sprintf("csv_K%d_%s", K, sample))
dir.create(out_dir, showWarnings = FALSE)

message(sprintf("K = %d, %s: N = %d, Nobs = %d; %d chains x %d threads; %d warmup + %d sampling; started %s",
  K, sample, standata$N, standata$Nobs, chains, threads, warmup, sampling, format(Sys.time())))
fit <- mod$sample(
  data = standata, init = inits, chains = chains, parallel_chains = chains,
  threads_per_chain = threads, iter_warmup = warmup, iter_sampling = sampling,
  seed = 20261025 + K, refresh = 25, output_dir = out_dir)

fit$save_object(file.path("fits", sprintf("lctjm_K%d_%s.RDS", K, sample)))
print(fit$diagnostic_summary())
print(fit$summary(c("alpha", "beta_s", "sigma_delta", "sigma_y", "tau")), n = 60)
message("finished ", format(Sys.time()))
