// Latent-class joint model with informative dropout (shared parameters).
//
// Longitudinal and membership parts reproduce the mpjlcmm design
// ns2-cur-age (designs/design-helpers.R). For participant i in class k,
// observation n of outcome j at centered age a_n:
//
//   Y_n = X_shape[n] * theta[j][k]'        class trajectory (intercept, 2-df
//                                           natural spline of age)
//         + X_obs[n] * beta_x[, j]          sex, education (centered), retest;
//                                           shared across classes
//         + b0_ij + b1_ij * a_n             random intercept (all outcomes) and
//                                           age slope (outcomes with
//                                           slope_index > 0), common to all
//                                           classes, independent across
//                                           outcomes
//         + e_n,   e_n ~ N(0, sigma_y[j])
//   P(c_i = k) = softmax(X_pi[i] * gamma)[k], class K the reference.
//
// Dropout (years since entry), Weibull with class-specific scale and shape:
//
//   h_i(t | k, b_i) = exp(log_lambda[k]) * rho_k * t^(rho_k - 1) * exp(eta_i)
//   H_i(t | k, b_i) = exp(log_lambda[k] + eta_i) * t^rho_k
//   eta_i = W[i] * beta_w  +  use_assoc * sum_a alpha[a] * bstd_i[a]
//
// where bstd_i[a] is one of participant i's random effects in SD units
// (assoc_outcome[a], intercept or slope per assoc_slope[a]), and
//
// event_i = 0: censored at T_i (still in the study), contribution -H(T_i)
//           1: left the study in (T_lo_i, T_i] (after the last visit, by the
//              next expected one), log(S(T_lo) - S(T)) =
//              -H(T_lo) + log1m_exp(-(H(T) - H(T_lo)))
//           2: exact event at T_i (known death), log h(T_i) - H(T_i)
//
// Switches (data):
//   use_surv = 0                  longitudinal + membership only: the same
//                                 model as the mpjlcmm fit (validation)
//   use_surv = 1, use_assoc = 0   dropout depends on class (and W) only:
//                                 the mpjlcmm survival-submodel version
//   use_surv = 1, use_assoc = 1   dropout also depends on the participant's
//                                 own random effects within class
//   assoc_type (with use_assoc = 1) how:
//     0  standardized intercepts and slopes, random effects sampled (z)
//     1  current value of the deviation from the class curve,
//        sum_a alpha[a] * (b0 + b1 * (age0_c + t)): eta_i + B_i t, with
//        the cumulative hazard by Gauss-Legendre (dropout_loglik_tv)
//     2  deviation at entry, b0 + b1 * age0_c, and slope b1 (raw units)
//     3  absolute value at entry: expected level (class curve and covariates
//        at entry, X_shape0[i] * theta[j][k]' + X_obs0[i] * beta_x[, j])
//        plus the deviation b0 + b1 * age0_c (raw units)
//   For 1, 2 and 3 every random effect is integrated out: given the outcome
//   data and class, the associated random effects are normal (closed form),
//   so the dropout likelihood is averaged over them by Gauss-Hermite
//   quadrature centered and scaled per participant and class (two
//   dimensions, eta and B, for 1; one for 2 and 3). No z is sampled.
//
// Random effects. The outcomes in the association (sampled[j] = 1: memory
// and executive function) have their random effects sampled (non-centered),
// since the hazard depends on them; z[i] holds participant i's standardized
// sampled random effects (for each sampled outcome, intercept then slope if
// any). The other outcomes' random effects are integrated out exactly: each
// of their blocks is multivariate normal with covariance
//   V = sigma^2 I + Z Sigma Z',  Z = [1, a] (or [1]),
// evaluated from sufficient statistics with the Woodbury identity. The same
// code is used for every switch setting. With no association (use_assoc = 0)
// every outcome can be integrated out (sampled all 0, R = 0, no z): the
// none_int and class_int links in link-data.R. z is the sliced argument of
// reduce_sum, so each slice carries only its own participants' random
// effects; all of z is written to the output (N x R per draw).
//
// Classes are summed out. Chains start at the mpjlcmm solution
// (prep-data.R), so class k starts as mpjlcmm class k; label switching is
// checked after fitting.
//
// Data layout: observations sorted by participant, then outcome, then age; a
// block is one participant's observations of one outcome.

functions {
  // dropout log likelihood of one participant under one class
  real dropout_loglik(int ev, real T, real T_lo, real log_lambda, real rho, real eta) {
    real H = exp(log_lambda + eta) * pow(T, rho);
    if (ev == 0) return -H;
    if (ev == 2) return log_lambda + log(rho) + (rho - 1) * log(T) + eta - H;
    // interval-censored; H(0) = 0 (avoids pow(0, rho), whose derivative in rho is NaN)
    real H_lo = T_lo > 0 ? exp(log_lambda + eta) * pow(T_lo, rho) : 0;
    return -H_lo + log1m_exp(H_lo - H);
  }

  // dropout log likelihood with log hazard eta + B t (current-value link).
  // With h(s) = exp(log_lambda + eta) rho s^(rho - 1) exp(B s), the
  // cumulative hazard (u = s^rho, u = t^rho v) is
  //   H(t) = exp(log_lambda + eta) t^rho int_0^1 exp(B t v^(1 / rho)) dv,
  // by Gauss-Legendre on [0, 1] (nodes gl_u, weights gl_w summing to 1). The
  // terms that do not depend on (eta, B) are precomputed per participant and
  // class: Tr = T^rho, uT = T * gl_u^(1 / rho) (and the same at T_lo).
  real dropout_loglik_tv(int ev, real T, real T_lo, real Tr, real Tr_lo, vector uT, vector uT_lo,
                         real log_lambda, real rho, real eta, real B, vector gl_w) {
    real H = exp(log_lambda + eta) * Tr * dot_product(gl_w, exp(B * uT));
    if (ev == 0) return -H;
    if (ev == 2) return log_lambda + log(rho) + (rho - 1) * log(T) + eta + B * T - H;
    real H_lo = T_lo > 0 ? exp(log_lambda + eta) * Tr_lo * dot_product(gl_w, exp(B * uT_lo)) : 0;
    return -H_lo + log1m_exp(H_lo - H);
  }

  // random-effect covariance of outcome j (intercept, and slope if s > 0)
  matrix re_cov(int j, int s, vector sd_int, vector sd_slp, vector rho) {
    if (s == 0) return rep_matrix(square(sd_int[j]), 1, 1);
    real cv = rho[s] * sd_int[j] * sd_slp[s];
    return [[square(sd_int[j]), cv], [cv, square(sd_slp[s])]];
  }

  // Coefficients of outcome j's random effects (b0, b1) in the integrated
  // association (assoc_type 1, 2 or 3): row 1 gives the time-constant part of
  // the log hazard, row 2 its slope in years since entry (a0: centered age
  // at entry).
  //   assoc_type 1 (current value): alpha_a * (b0 + b1 * (a0 + t))
  //   assoc_type 2 (at entry + slope): alpha_a * (b0 + b1 * a0) for
  //                assoc_slope[a] = 0, alpha_a * b1 for assoc_slope[a] = 1
  //   assoc_type 3 (absolute at entry): as 2 for the deviation; the expected
  //                level is added in subject_loglik
  matrix assoc_coef(int j, int q, int assoc_type, real a0, array[] int assoc_outcome,
                    array[] int assoc_slope, vector alpha) {
    matrix[2, q] G = rep_matrix(0, 2, q);
    for (a in 1:size(alpha)) if (assoc_outcome[a] == j) {
      if (assoc_type == 1 || assoc_slope[a] == 0) {
        G[1, 1] += alpha[a];
        if (q == 2) G[1, 2] += alpha[a] * a0;
        if (assoc_type == 1 && q == 2) G[2, 2] += alpha[a];
      } else if (q == 2) {
        G[1, 2] += alpha[a];
      }
    }
    return G;
  }

  // class-specific log likelihood (K-vector, including the log membership
  // probabilities) of participant i given their sampled random effects zi
  vector subject_loglik(int i, vector zi,
                    vector Y, vector age_c, matrix X_obs, matrix X_shape,
                    array[] int outcome, array[] int block_start, array[] int block_end,
                    array[] int subj_block_start, array[] int subj_block_end,
                    array[] int slope_index, array[] int sampled,
                    array[] int z_int, array[] int z_slp,
                    matrix X_pi, vector T, vector T_lo, array[] int event,
                    matrix W, array[] int assoc_outcome, array[] int assoc_slope,
                    int use_surv, int use_assoc, int K,
                    int assoc_type, array[] int is_assoc, vector age0_c,
                    matrix X_shape0, matrix X_obs0,
                    vector gh_z, vector gh_logw, vector gl_u, vector gl_w,
                    array[] matrix theta, matrix beta_x, matrix gamma, vector sigma_y,
                    vector sd_int, vector sd_slp, vector rho,
                    vector log_lambda, vector rho_w, vector beta_w, vector alpha) {
    int Qc = cols(X_shape);
    vector[K] lp = log_softmax(append_row((X_pi[i] * gamma)', 0));
    // integrated association: the log hazard is eta0 + Ab + B t with (Ab, B)
    // normal given the data and class, mean (mA[k], mB[k]), covariance V
    int integ = use_surv && use_assoc && assoc_type > 0;
    vector[K] mA = rep_vector(0, K);
    vector[K] mB = rep_vector(0, K);
    matrix[2, 2] V = rep_matrix(0, 2, 2);
    array[size(is_assoc)] int seen = rep_array(0, size(is_assoc));
    for (b in subj_block_start[i]:subj_block_end[i]) {
      int n1 = block_start[b];
      int n2 = block_end[b];
      int m = n2 - n1 + 1;
      int j = outcome[n1];
      int s = slope_index[j];
      vector[m] e = Y[n1:n2] - X_obs[n1:n2] * col(beta_x, j);
      matrix[m, Qc] Xs = X_shape[n1:n2];
      real s2 = square(sigma_y[j]);
      if (sampled[j]) {
        // conditional on the sampled random effects
        real b0 = sd_int[j] * zi[z_int[j]];
        real b1 = 0;
        if (s) b1 = sd_slp[s] * (rho[s] * zi[z_int[j]] + sqrt(1 - square(rho[s])) * zi[z_slp[j]]);
        e -= b0 + b1 * age_c[n1:n2];
        real ee = dot_self(e);
        vector[Qc] Xe = Xs' * e;
        matrix[Qc, Qc] XtX = crossprod(Xs);
        real c0 = -0.5 * m * log(2 * pi()) - m * log(sigma_y[j]);
        for (k in 1:K) {
          row_vector[Qc] th = theta[j][k];
          lp[k] += c0 - 0.5 / s2 * (ee - 2 * th * Xe + quad_form(XtX, th'));
        }
      } else {
        // random effects integrated out: r = e - Xs * theta_k ~ N(0, V),
        // V = s2 I + Z Sigma Z';  with A = I + Sigma Z'Z / s2 and
        // C = A^-1 Sigma = (Sigma^-1 + Z'Z / s2)^-1:
        //   log|V| = m log s2 + log|A|
        //   r' V^-1 r = (r'r - (Z'r)' C (Z'r) / s2) / s2
        // In the integrated association, b | data, class k is normal with
        // mean C Z'r / s2 and covariance C; it enters the hazard through G b.
        int q = s ? 2 : 1;
        matrix[m, q] Z;
        matrix[q, q] Sigma = re_cov(j, s, sd_int, sd_slp, rho);
        Z[, 1] = rep_vector(1, m);
        if (s) Z[, 2] = age_c[n1:n2];
        matrix[q, q] ZtZ = crossprod(Z);
        matrix[q, q] A = diag_matrix(rep_vector(1, q)) + Sigma * ZtZ / s2;
        matrix[q, q] C = mdivide_left(A, Sigma);
        C = 0.5 * (C + C');
        real c0 = -0.5 * (m * log(2 * pi()) + m * log(s2) + log_determinant(A));
        real ee = dot_self(e);
        vector[Qc] Xe = Xs' * e;
        matrix[Qc, Qc] XtX = crossprod(Xs);
        vector[q] Ze = Z' * e;
        matrix[q, Qc] ZtX = Z' * Xs;
        int assoc_j = integ && is_assoc[j];
        matrix[2, q] G;
        if (assoc_j) {
          G = assoc_coef(j, q, assoc_type, age0_c[i], assoc_outcome, assoc_slope, alpha);
          V += quad_form(C, G');
          seen[j] = 1;
        }
        for (k in 1:K) {
          vector[Qc] th = theta[j][k]';
          real rr = ee - 2 * dot_product(th, Xe) + quad_form(XtX, th);
          vector[q] Zr = Ze - ZtX * th;
          lp[k] += c0 - 0.5 / s2 * (rr - quad_form(C, Zr) / s2);
          if (assoc_j) {
            vector[2] m_k = G * (C * Zr / s2);
            mA[k] += m_k[1];
            mB[k] += m_k[2];
          }
        }
      }
    }
    if (integ) {
      // associated outcomes not observed: random effects at their prior
      for (j in 1:size(is_assoc)) if (is_assoc[j] && !seen[j]) {
        int s = slope_index[j];
        int q = s ? 2 : 1;
        matrix[2, q] G = assoc_coef(j, q, assoc_type, age0_c[i], assoc_outcome, assoc_slope, alpha);
        V += quad_form(re_cov(j, s, sd_int, sd_slp, rho), G');
      }
      // absolute value at entry: add the expected level, fixed given class
      if (assoc_type == 3) for (a in 1:size(alpha)) {
        int j = assoc_outcome[a];
        real xb = X_obs0[i] * col(beta_x, j);
        for (k in 1:K) mA[k] += alpha[a] * (X_shape0[i] * theta[j][k]' + xb);
      }
      // Gauss-Hermite over (Ab, B), centered and scaled per participant and
      // class (pseudo-adaptive); the jitter keeps the square roots
      // differentiable at alpha = 0
      real eta0 = W[i] * beta_w;
      real L11 = sqrt(V[1, 1] + 1e-12);
      real L21 = V[1, 2] / L11;
      real L22 = sqrt(fmax(V[2, 2] - square(L21), 0) + 1e-12);
      int n = rows(gh_z);
      for (k in 1:K) {
        if (assoc_type >= 2) {
          vector[n] f;
          for (g in 1:n)
            f[g] = gh_logw[g] + dropout_loglik(event[i], T[i], T_lo[i], log_lambda[k], rho_w[k],
                                               eta0 + mA[k] + L11 * gh_z[g]);
          lp[k] += log_sum_exp(f);
        } else {
          vector[n * n] f;
          vector[rows(gl_u)] up = pow(gl_u, inv(rho_w[k]));
          real Tr = pow(T[i], rho_w[k]);
          real Tr_lo = T_lo[i] > 0 ? pow(T_lo[i], rho_w[k]) : 0;
          vector[rows(gl_u)] uT = T[i] * up;
          vector[rows(gl_u)] uT_lo = T_lo[i] * up;
          for (g in 1:n) {
            real eta_g = eta0 + mA[k] + L11 * gh_z[g];
            real B_g = mB[k] + L21 * gh_z[g];
            for (h in 1:n)
              f[(g - 1) * n + h] = gh_logw[g] + gh_logw[h]
                + dropout_loglik_tv(event[i], T[i], T_lo[i], Tr, Tr_lo, uT, uT_lo,
                                    log_lambda[k], rho_w[k], eta_g, B_g + L22 * gh_z[h], gl_w);
          }
          lp[k] += log_sum_exp(f);
        }
      }
    } else if (use_surv) {
      real eta = W[i] * beta_w;
      if (use_assoc) for (a in 1:size(alpha)) {
        int j = assoc_outcome[a];
        int s = slope_index[j];
        eta += alpha[a] * (assoc_slope[a]
                 ? rho[s] * zi[z_int[j]] + sqrt(1 - square(rho[s])) * zi[z_slp[j]]
                 : zi[z_int[j]]);
      }
      for (k in 1:K) lp[k] += dropout_loglik(event[i], T[i], T_lo[i], log_lambda[k], rho_w[k], eta);
    }
    return lp;
  }

  real partial_sum(array[] vector z_slice, int start, int end,
                   vector Y, vector age_c, matrix X_obs, matrix X_shape,
                   array[] int outcome, array[] int block_start, array[] int block_end,
                   array[] int subj_block_start, array[] int subj_block_end,
                   array[] int slope_index, array[] int sampled,
                   array[] int z_int, array[] int z_slp,
                   matrix X_pi, vector T, vector T_lo, array[] int event,
                   matrix W, array[] int assoc_outcome, array[] int assoc_slope,
                   int use_surv, int use_assoc, int K,
                   int assoc_type, array[] int is_assoc, vector age0_c,
                   matrix X_shape0, matrix X_obs0,
                   vector gh_z, vector gh_logw, vector gl_u, vector gl_w,
                   array[] matrix theta, matrix beta_x, matrix gamma, vector sigma_y,
                   vector sd_int, vector sd_slp, vector rho,
                   vector log_lambda, vector rho_w, vector beta_w, vector alpha) {
    real total = 0;
    for (i in start:end) {
      vector[rows(z_slice[1])] zi = z_slice[i - start + 1];
      total += std_normal_lpdf(zi);
      total += log_sum_exp(subject_loglik(i, zi, Y, age_c, X_obs, X_shape, outcome,
        block_start, block_end, subj_block_start, subj_block_end, slope_index, sampled,
        z_int, z_slp, X_pi, T, T_lo, event, W, assoc_outcome, assoc_slope,
        use_surv, use_assoc, K, assoc_type, is_assoc, age0_c, X_shape0, X_obs0, gh_z, gh_logw, gl_u, gl_w,
        theta, beta_x, gamma, sigma_y, sd_int, sd_slp, rho,
        log_lambda, rho_w, beta_w, alpha));
    }
    return total;
  }
}

data {
  int<lower=1> N;
  int<lower=1> J;
  int<lower=2> K;
  int<lower=0> S;                  // outcomes with a random slope
  int<lower=1> Nobs;
  int<lower=1> Nblock;
  int<lower=0> P;                  // observation-level covariates
  int<lower=1> Q;                  // trajectory basis columns (incl. intercept)
  int<lower=1> P_pi;               // membership design columns (incl. intercept)
  int<lower=0> P_w;                // dropout hazard covariates

  vector[Nobs] Y;
  vector[Nobs] age_c;
  array[Nobs] int<lower=1, upper=J> outcome;
  matrix[Nobs, P] X_obs;
  matrix[Nobs, Q] X_shape;
  array[Nblock] int<lower=1, upper=Nobs> block_start;
  array[Nblock] int<lower=1, upper=Nobs> block_end;
  array[N] int<lower=1, upper=Nblock> subj_block_start;
  array[N] int<lower=1, upper=Nblock> subj_block_end;
  array[J] int<lower=0, upper=S> slope_index;
  array[J] int<lower=0, upper=1> sampled;   // random effects sampled (1) or integrated out (0)
  matrix[N, P_pi] X_pi;

  vector<lower=0>[N] T;            // censoring, interval upper bound, or event time
  vector<lower=0>[N] T_lo;         // interval lower bound (last seen), event = 1
  array[N] int<lower=0, upper=2> event;
  matrix[N, P_w] W;
  int<lower=0> A;
  array[A] int<lower=1, upper=J> assoc_outcome;
  array[A] int<lower=0, upper=1> assoc_slope;

  int<lower=0, upper=1> use_surv;
  int<lower=0, upper=1> use_assoc;
  // association with integrated random effects (sampled = 0 for the
  // associated outcomes): 0 none (sampled random effects, standardized),
  // 1 current value of the deviation from the class curve, 2 deviation at
  // entry and slope (raw outcome units), 3 absolute value at entry
  int<lower=0, upper=3> assoc_type;
  vector[N] age0_c;                // centered age at entry (time 0)
  matrix[N, Q] X_shape0;           // trajectory basis at entry age (assoc_type 3)
  matrix[N, P] X_obs0;             // covariates at entry, retest = 0 (assoc_type 3)
  int<lower=1> n_gh;               // Gauss-Hermite nodes per dimension (standard normal)
  vector[n_gh] gh_z;
  vector[n_gh] gh_logw;            // log weights, summing to 1
  int<lower=1> n_gl;               // Gauss-Legendre nodes on [0, 1] (cumulative hazard)
  vector<lower=0, upper=1>[n_gl] gl_u;
  vector<lower=0>[n_gl] gl_w;
  int<lower=1> grainsize;
  int<lower=0, upper=1> save_subject_gq;
}

transformed data {
  // positions of each sampled outcome's intercept and slope in z[i]
  array[J] int z_int = rep_array(0, J);
  array[J] int z_slp = rep_array(0, J);
  int R = 0;
  for (j in 1:J) if (sampled[j]) {
    R += 1;
    z_int[j] = R;
    if (slope_index[j]) {
      R += 1;
      z_slp[j] = R;
    }
  }
  array[J] int is_assoc = rep_array(0, J);
  for (a in 1:A) {
    is_assoc[assoc_outcome[a]] = 1;
    if (assoc_type == 0 && !sampled[assoc_outcome[a]])
      reject("association with an outcome whose random effects are integrated out");
    if (assoc_type > 0 && sampled[assoc_outcome[a]])
      reject("integrated association (assoc_type > 0) with an outcome whose random effects are sampled");
    if (assoc_type == 3 && assoc_slope[a])
      reject("absolute value at entry (assoc_type 3) takes no slope terms");
    if (assoc_slope[a] && slope_index[assoc_outcome[a]] == 0)
      reject("association with a slope for an outcome without a random slope");
  }
  for (i in 1:N) if (event[i] == 1 && !(T_lo[i] < T[i]))
    reject("interval-censored participant ", i, " needs T_lo < T");
}

parameters {
  array[J] matrix[K, Q] theta;
  matrix[P, J] beta_x;
  matrix[P_pi, K - 1] gamma;
  vector<lower=0>[J] sigma_y;
  vector<lower=0>[J] sd_int;
  vector<lower=0>[S] sd_slp;
  vector<lower=-1, upper=1>[S] rho;
  array[N] vector[R] z;
  vector[K] log_lambda;
  vector[K] log_rho;
  vector[P_w] beta_w;
  vector[A] alpha;
}

model {
  vector[K] rho_w = exp(log_rho);
  for (j in 1:J) to_vector(theta[j]) ~ normal(0, 5);
  to_vector(beta_x) ~ normal(0, 2);
  to_vector(gamma) ~ normal(0, 10);
  sigma_y ~ normal(0, 1);
  sd_int ~ normal(0, 1);
  sd_slp ~ normal(0, 0.1);
  // z ~ std_normal() is in partial_sum
  if (use_surv) {
    log_lambda ~ normal(-2, 2);
    log_rho ~ normal(0, 1);
    beta_w ~ normal(0, 1);
  } else {
    // not in the likelihood: keep them proper and away from the sampler's way
    log_lambda ~ std_normal();
    log_rho ~ std_normal();
    beta_w ~ std_normal();
  }
  alpha ~ normal(0, 1);            // only in the likelihood when use_assoc = 1

  target += reduce_sum(partial_sum, z, grainsize,
    Y, age_c, X_obs, X_shape, outcome, block_start, block_end,
    subj_block_start, subj_block_end, slope_index, sampled, z_int, z_slp,
    X_pi, T, T_lo, event, W, assoc_outcome, assoc_slope, use_surv, use_assoc, K,
    assoc_type, is_assoc, age0_c, X_shape0, X_obs0, gh_z, gh_logw, gl_u, gl_w,
    theta, beta_x, gamma, sigma_y, sd_int, sd_slp, rho,
    log_lambda, rho_w, beta_w, alpha);
}

generated quantities {
  // posterior class probabilities and log likelihood per participant, given
  // the drawn sampled random effects (saved only if save_subject_gq == 1)
  matrix[save_subject_gq ? N : 0, K] class_prob;
  vector[save_subject_gq ? N : 0] log_lik;
  if (save_subject_gq) {
    vector[K] rho_w = exp(log_rho);
    for (i in 1:N) {
      vector[K] lp = subject_loglik(i, z[i], Y, age_c, X_obs, X_shape, outcome,
        block_start, block_end, subj_block_start, subj_block_end, slope_index, sampled,
        z_int, z_slp, X_pi, T, T_lo, event, W, assoc_outcome, assoc_slope,
        use_surv, use_assoc, K, assoc_type, is_assoc, age0_c, X_shape0, X_obs0, gh_z, gh_logw, gl_u, gl_w,
        theta, beta_x, gamma, sigma_y, sd_int, sd_slp, rho,
        log_lambda, rho_w, beta_w, alpha);
      class_prob[i] = softmax(lp)';
      log_lik[i] = log_sum_exp(lp);
    }
  }
}
