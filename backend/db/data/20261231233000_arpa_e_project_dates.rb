# Crawl, 31 Dec 2026: 105 published ARPA-E awards take their project's own start and end dates. They carried the day
# ARPA-E announced the project, a median of a year before it started, and no end. Data Quality asked for it; the
# dates are ARPA-E's own (its project index, term_start and term_end, read 31 Dec 2026). The reader in this release
# takes the same dates, so the next crawl finds them already here and adds its quote, and asks nobody.
#
# Also: four awards still waiting for a person get the same dates on their claim, so the crawl doesn't add a second
# one; and Westinghouse's award follows its project page, which ARPA-E renamed (the old address redirects to the new).
#
# Merging this PR is Tosin's approval. An award changes only while it is published, under this address, with the start
# date it had on 31 Dec and no end date. Anything else is left as it is and named, so a rerun changes nothing.
class ArpaEProjectDates < DeployData::Migration
  BY = "human:tosin"
  PAGES = "https://arpa-e.energy.gov/programs-and-initiatives/search-all-projects/"
  WHY = "The project's own dates in ARPA-E's project index, not the day ARPA-E announced it"
  # Westinghouse's PowerBlock award: [ id, address now, new address ].
  RENAMED = [ 255, "powerblock-additively-manufactured-metallic-fuel", "powerblock-additively-manufactured-tru-bearing-metallic-fuel" ].freeze

  # [ award, project page, start now, project start, project end ]
  AWARDS = [
    [ 82, "closing-cycle-nucycle", "2022-03-15", "2023-03-07", "2028-06-16" ],
    [ 83, "modular-power-fluidics-and-online-optical-spectroscopy-reprocessing-separation-plant-accountancy", "2022-03-15", "2023-04-03", "2026-11-28" ],
    [ 84, "radioisotope-capture-intensification-using-rotating-packed-bed-contactors", "2022-03-15", "2023-01-16", "2027-07-15" ],
    [ 88, "pyrochemical-dissolution-lwr-spent-fuel-actinide-recovery-advanced-reactors", "2022-03-15", "2023-01-18", "2026-07-17" ],
    [ 89, "development-technical-and-business-case-establishment-advanced-fuel-cycle-enterprise", "2022-03-15", "2023-04-13", "2026-12-12" ],
    [ 90, "group-hexavalent-actinide-separation-single-step-proliferation-resistant-approach-nuclear-fuel-reprocessing", "2022-03-15", "2023-03-01", "2027-08-28" ],
    [ 91, "technical-approach-achieving-attractive-ads-economics-based-near-term-high-current-cyclotrons", "2024-07-16", "2025-09-19", "2028-09-18" ],
    [ 92, "reduce-recover-elements-destroy-undesirables-create-energy", "2024-07-16", "2025-09-15", "2028-09-14" ],
    [ 93, "einstein-enhanced-integrated-nuclear-systems-transmutation-and-efficient-isolation-nuclides", "2024-07-16", "2025-09-03", "2028-09-02" ],
    [ 94, "compact-deuteron-accelerator-produce-neutrons-transmutation-used-nuclear-fuel", "2024-07-16", "2026-08-26", "2029-08-31" ],
    [ 95, "nb3sn-proton-driver-linac-accelerator-driven-systems", "2024-07-16", "2026-02-13", "2029-02-18" ],
    [ 96, "liquid-lead-suspended-fuel-subcritical-fission-blanket-nuclear-waste-transmutation", "2024-07-16", "2025-09-08", "2028-09-07" ],
    [ 97, "complexion-engineered-nanocrystalline-tungsten-alloy-plasma-facing-materials-long-pulse-tokamak-operation", "2024-01-11", "2025-08-01", "2028-07-31" ],
    [ 98, "graded-gradient-composites-radiation-amorphization-enabled-dimensional-stability-and-energy-dissipation", "2024-01-11", "2025-11-05", "2028-11-04" ],
    [ 99, "monochromatic-assays-yielding-enhanced-reliability-mayer", "2022-03-15", "2023-04-11", "2026-10-14" ],
    [ 100, "highly-efficient-electrochemical-oxide-reduction-utru-recovery-lwr-fuel", "2022-03-15", "2023-02-16", "2026-05-15" ],
    [ 101, "development-robust-anode-materials-electrochemical-recovery-actinide-elements-used-nuclear-fuel", "2022-03-15", "2023-04-03", "2026-04-02" ],
    [ 102, "upwards-universal-performance-criteria-and-canister-advanced-reactor-waste-form-acceptance-borehole-and-mined-repositories-considering-design-safety", "2021-05-19", "2022-07-15", "2026-07-14" ],
    [ 104, "novel-phosphate-waste-forms-enable-efficient-dehalogenation-and-immobilization-salt-waste", "2021-05-19", "2022-05-02", "2027-02-01" ],
    [ 106, "traveling-molten-zone-refining-process-development-innovative-fuel-cycle-solutions", "2021-05-19", "2022-04-04", "2025-11-03" ],
    [ 107, "self-powered-wireless-hybrid-densitylevel-sensing-differential-pressure-sensors-safeguarding-and-monitoring-electrochemical-processing-nuclear-spent-fuel", "2022-03-15", "2023-03-07", "2026-11-06" ],
    [ 111, "gas-treatment-process-conditioning-and-recycling-facilities", "2021-05-19", "2023-01-23", "2025-06-22" ],
    [ 112, "pioneering-cermet-waste-form-disposal-waste-streams-advanced-reactors-pace-forward", "2021-05-19", "2022-07-15", "2027-04-14" ],
    [ 113, "matricy-matrix-engineered-triso-compacts-enabling-advanced-reactor-fuel-cycles", "2021-05-19", "2022-06-10", "2026-07-06" ],
    [ 114, "enabling-near-term-commercialization-electrorefining-facility-close-metal-fuel-cycle", "2021-05-19", "2022-07-15", "2026-08-05" ],
    [ 177, "non-neutron-transmutation-used-nuclear-fuel", "2021-02-11", "2022-04-29", "2025-07-28" ],
    [ 178, "advanced-facility-design-and-aiml-enabled-safeguards-establish-secure-economical-recycling-fast-reactor-fuels", "2021-02-11", "2022-06-22", "2025-12-21" ],
    [ 179, "build-replace-new-paradigm-reducing-advanced-reactor-om-costs", "2019-10-02", "2020-10-01", "2023-09-30" ],
    [ 180, "advanced-operation-maintenance-techniques-implemented-xe-100-plant-digital-twin-reduce-fixed-om-cost", "2019-10-02", "2021-01-05", "2023-10-07" ],
    [ 182, "digital-twin-based-asset-performance-and-reliability-diagnosis-htgr-reactor-cavity-cooling-system-using-metroscope", "2019-10-02", "2020-10-01", "2027-03-31" ],
    [ 183, "ai-enabled-predictive-maintenance-digital-twins-advanced-nuclear-reactors", "2019-10-02", "2020-09-10", "2023-09-09" ],
    [ 184, "generation-critical-irradiation-data-enable-digital-twinning-molten-salt-reactors", "2019-10-02", "2020-09-30", "2024-07-31" ],
    [ 186, "distributed-nuclear-reactor-core-monitoring-single-crystal-harsh-environment-optical-fibers", "2019-05-30", "2019-10-15", "2022-05-31" ],
    [ 187, "next-generation-metal-fuel", "2019-05-30", "2020-01-01", "2022-06-30" ],
    [ 188, "multimetallic-layered-composites-mmlcs-rapid-economical-advanced-reactor-deployment", "2017-12-13", "2019-05-29", "2022-11-30" ],
    [ 190, "advanced-manufacturing-embedded-heat-pipe-nuclear-hybrid-reactor", "2017-12-13", "2019-04-25", "2025-06-28" ],
    [ 191, "mems-rf-accelerators-nuclear-energy-and-advanced-manufacturing", "2017-12-13", "2019-02-21", "2024-02-20" ],
    [ 193, "technology-enabling-zero-epz-micro-modular-reactors", "2017-10-20", "2019-03-13", "2022-03-12" ],
    [ 194, "self-regulating-solid-core-block-inherently-safe-heat-pipe-reactor", "2017-10-20", "2018-08-29", "2025-07-30" ],
    [ 195, "magnetically-suspended-canned-rotor-pumps-integral-molten-salt-reactor", "2017-10-20", "2019-07-29", "2022-07-31" ],
    [ 196, "enabling-load-following-capability-transatomic-power-msr", "2017-10-20", "2018-06-28", "2021-09-30" ],
    [ 197, "management-and-control-system-advanced-reactors", "2017-10-20", "2018-10-01", "2021-09-30" ],
    [ 199, "microfluidic-alpha-spectrometer-materials-accountancy-and-control-liquid-fueled-molten-salt-reactors", "2021-02-11", "2022-08-29", "2026-09-24" ],
    [ 200, "semiconductor-fast-neutron-detectors", "2021-02-11", "2022-04-19", "2025-04-18" ],
    [ 203, "cost-ssr-composite-structural-technologies-ssr", "2017-10-20", "2019-04-09", "2022-03-31" ],
    [ 204, "machine-learning-alloy-discovery-coupled-geometric-optimization-functionally-graded-liquid-metal-first-wall", "2024-01-11", "2024-12-12", "2027-07-08" ],
    [ 205, "novel-liquid-metal-plasma-facing-component-alloys", "2024-01-11", "2025-01-14", "2027-01-14" ],
    [ 206, "refractory-alloys-ductility-and-strength-rads", "2024-01-11", "2025-01-17", "2028-01-16" ],
    [ 207, "ferritic-and-vanadium-alloys-nanoparticle-strengthening-fusion-fava-nsf", "2024-01-11", "2025-01-10", "2028-01-09" ],
    [ 208, "centralized-and-demand-radiation-transport-and-techno-economics-cortex-fusion-material-engineering", "2024-01-11", "2024-12-19", "2027-12-18" ],
    [ 209, "design-and-development-composited-low-activation-uhtc-materials-very-high-temperature-first-wall-application", "2024-01-11", "2025-07-02", "2028-07-01" ],
    [ 210, "ultra-high-power-photoneutralization-cavity-neutral-beam-injection-fusion-reactors", "2023-11-09", "2024-07-17", "2026-07-16" ],
    [ 211, "development-next-generation-diode-laser-pumps-inertial-confinement-fusion-icf", "2023-11-07", "2024-12-31", "2026-03-01" ],
    [ 212, "longer-wavelength-lasers-inertial-fusion-energy-laser-plasma-instability-control-machine-learning-optimum-spike-trains-uneven-duration-and-delay-stud-pulses", "2021-02-11", "2022-09-20", "2025-09-19" ],
    [ 214, "advanced-manufacturing-high-entropy-alloys-cost-effective-plasma-facing-components-fusion-power-generation", "2021-02-11", "2023-09-01", "2026-02-28" ],
    [ 215, "plasma-guns-magnetized-fuel-targets-pjmif", "2020-05-20", "2020-03-27", "2021-03-26" ],
    [ 216, "enhanced-shield-critical-materials-technology-enabling-compact-superconducting-tokamaks", "2020-02-13", "2021-03-15", "2025-03-14" ],
    [ 217, "wide-bandgap-semiconductor-amplifiers-plasma-heating-and-control", "2020-02-13", "2021-04-26", "2024-01-25" ],
    [ 219, "fusion-energy-reactor-models-integrator-fermi", "2020-02-13", "2021-01-11", "2024-12-31" ],
    [ 220, "advance-castable-nanostructured-alloys-first-wallblanket-applications", "2020-02-13", "2021-03-15", "2025-09-14" ],
    [ 221, "microstructure-optimization-and-novel-processing-development-ods-steels-fusion-environments", "2020-02-13", "2021-02-25", "2024-05-15" ],
    [ 222, "interfacial-engineered-membranes-efficient-tritium-extraction", "2020-02-13", "2021-01-01", "2024-12-31" ],
    [ 223, "plasma-facing-component-innovations-advanced-manufacturing-and-design", "2020-02-13", "2021-01-11", "2025-01-31" ],
    [ 224, "em-enhanced-hypor-loop-fast-fusion-fuel-cycles", "2020-02-13", "2021-03-01", "2024-11-30" ],
    [ 226, "radio-frequency-tools-breakthrough-fusion-concepts", "2019-11-07", "2020-08-11", "2024-02-10" ],
    [ 227, "argon-fluoride-laser-enabler-low-cost-inertial-fusion-energy", "2019-11-07", "2020-09-10", "2025-01-31" ],
    [ 228, "data-enabled-fusion-technology", "2019-11-07", "2020-10-01", "2024-09-30" ],
    [ 229, "demonstration-low-density-high-performance-operation-sustained-spheromaks-and-favorable-scalability-toward-compact-low-cost-fusion-power-plants", "2019-11-07", "2020-07-01", "2023-06-30" ],
    [ 230, "non-planar-capability-hts-magnet-coil-additive-manufactured-components", "2019-11-07", "2020-09-08", "2023-03-31" ],
    [ 231, "conditions-high-yield-muon-catalyzed-fusion", "2019-11-07", "2020-08-01", "2023-09-30" ],
    [ 233, "magnetic-field-vector-measurements-using-doppler-free-saturation-spectroscopy", "2019-11-07", "2020-05-01", "2021-10-31" ],
    [ 234, "sheared-flow-stabilized-z-pinch-performance-improvement", "2019-11-07", "2020-07-01", "2023-06-30" ],
    [ 235, "target-formation-and-integrated-experiments-plasma-jet-driven-magneto-inertial-fusion", "2019-11-07", "2020-06-29", "2026-04-25" ],
    [ 236, "portable-neutron-and-soft-x-ray-diagnostics-transformative-fusion-energy-concepts", "2019-07-03", "2019-11-01", "2023-09-30" ],
    [ 240, "novel-rf-plasma-heating-low-radioactivity-compact-fusion-devices", "2017-12-13", "2019-03-25", "2022-05-31" ],
    [ 241, "electrode-technology-development-sheared-flow-z-pinch-fusion-reactor", "2017-12-13", "2019-07-30", "2022-07-29" ],
    [ 242, "stable-magnetized-target-fusion-plasmas", "2015-09-28", "2017-09-29", "2019-03-28" ],
    [ 243, "mems-based-drivers-fusion", "2014-08-24", "2015-08-01", "2018-06-30" ],
    [ 244, "heating-and-compression-mechanisms-fusion", "2014-08-24", "2015-10-01", "2018-12-31" ],
    [ 245, "stabilized-liner-compressor-low-cost-fusion", "2014-08-24", "2015-10-01", "2018-10-31" ],
    [ 246, "magnetization-and-heating-tools-low-cost-fusion", "2014-08-24", "2015-08-15", "2018-11-24" ],
    [ 249, "plasma-liners-fusion", "2014-08-24", "2015-08-01", "2020-06-30" ],
    [ 250, "plasma-accelerator-ssx", "2014-08-24", "2015-09-28", "2019-11-30" ],
    [ 251, "staged-z-pinch-target-fusion", "2014-08-24", "2015-10-01", "2019-03-31" ],
    [ 252, "flow-z-pinch-fusion", "2014-08-24", "2015-08-24", "2020-06-30" ],
    [ 254, "electromagnetic-and-particle-diagnostics-transformative-fusion-energy-concepts", "2019-11-07", "2020-07-01", "2023-09-30" ],
    [ 261, "addressing-cesium-problem-negative-hydrogen-ion-sources", "2026-01-22", "2026-05-22", "2028-05-21" ],
    [ 267, "development-robust-anode-materials-electrochemical-recovery-actinide-elements-used-nuclear-fuel-0", "2022-03-15", "2026-03-27", "2027-09-26" ],
    [ 268, "accelerated-materials-design-molten-salt-technologies-using-innovative-high-throughput-methods", "2017-12-13", "2019-02-04", "2022-08-03" ],
    [ 270, "design-complex-high-performance-armor-materials", "2024-01-11", "2026-04-14", "2029-04-14" ],
    [ 271, "advanced-hts-conductors-customized-fusion", "2020-02-13", "2021-03-01", "2024-08-31" ],
    [ 273, "renewable-low-z-wall-fusion-reactors-built-tritium-recovery", "2020-02-13", "2021-02-01", "2024-07-31" ],
    [ 274, "centrifugal-mirror-fusion-experiment", "2019-11-07", "2020-07-07", "2025-07-06" ],
    [ 275, "hts-axisymmetric-magnetic-mirror-faster-path-lower-cost-fusion-energy", "2019-11-07", "2020-10-01", "2024-09-30" ],
    [ 276, "stellarator-simplification-using-permanent-magnets", "2019-11-07", "2020-09-15", "2022-09-30" ],
    [ 277, "simulation-resource-team-innovative-fusion-concepts", "2019-11-07", "2020-06-01", "2025-12-31" ],
    [ 278, "fusion-costing-study-and-capability", "2019-11-07", "2020-12-01", "2024-04-29" ],
    [ 279, "advanced-inertial-fusion-energy-target-designs-and-driver-development", "2019-11-07", "2020-06-18", "2023-06-17" ],
    [ 281, "electron-density-profile-measurements-using-uspr", "2019-07-03", "2019-12-04", "2022-12-03" ],
    [ 282, "portable-ion-energy-diagnostic-transformative-arpa-e-fusion-energy-rd", "2019-07-03", "2019-10-01", "2021-12-31" ],
    [ 283, "lle-diagnostic-resource-team-advancement-innovative-fusion-concepts", "2019-07-03", "2020-01-08", "2022-06-30" ],
    [ 284, "portable-optical-thomson-scattering-system", "2019-07-03", "2019-10-25", "2023-03-24" ],
    [ 285, "absolute-neutron-rate-measurement-and-non-thermalthermonuclear-fusion-differentiation", "2019-07-03", "2019-11-01", "2022-08-30" ],
    [ 287, "batch-wise-improvement-reduced-design-space-using-holistic-optimization-technique-fusion-environments-birdshot-fuse", "2024-01-11", "2024-12-12", "2027-12-11" ],
    [ 311, "highly-reliable-ion-source-and-injection-beamline-maximize-proton-beam-availability", "2024-07-16", "2027-01-01", "2029-12-31" ]
  ].freeze

  # [ claim, project page, start now, project start, project end ]
  WAITING = [
    [ 3889, "machine-learning-automated-maintenance-future-msr", "2019-05-30", "2019-10-01", "2022-09-30" ],
    [ 4214, "combinatorial-modeling-screening-and-development-tungsten-ceramic-composites-gradient-microstructure-improved-radiation-tolerant-plasma-facing-materials", "2024-01-11", "2025-01-07", "2028-01-06" ],
    [ 4413, "application-plasma-window-technology-enable-ultra-high-flux-dt-neutron-source", "2020-02-13", "2021-03-08", "2023-03-07" ],
    [ 13503, "high-efficiency-continuous-wave-rf-sources-high-power-particle-accelerators", "2024-07-16", "2026-08-24", "2029-08-23" ]
  ].freeze

  def up
    moved = AWARDS.count { |row| move_award(*row) }
    say "Gave #{moved} of #{AWARDS.size} ARPA-E awards their project's own start and end dates"
    updated = WAITING.count { |row| move_claim(*row) }
    say "Gave #{updated} of #{WAITING.size} waiting ARPA-E awards the same"
    follow_rename(*RENAMED)
  end

  private
    def move_award(id, page, from, starts_on, ends_on)
      award = DealTerm.lock.find_by(id:)
      skip = if award.nil? then "no award has this id"
      elsif award.external_id != PAGES + page then "it is now under #{award.external_id}"
      elsif [ award.starts_on.to_s, award.ends_on.to_s ] == [ starts_on, ends_on ] then "already has these dates"
      elsif !award.verified? then "it is #{award.verification_status}, not published"
      elsif award.starts_on.to_s != from || award.ends_on then "its dates are now #{award.starts_on} to #{award.ends_on || 'no end'}"
      end
      return skipped("award #{id} (#{page})", skip) if skip

      write(id, starts_on:, ends_on:, why: WHY)
      say "Award #{id} (#{page}): #{from} is now #{starts_on} to #{ends_on}"
      true
    end

    def move_claim(id, page, from, starts_on, ends_on)
      claim = Candidate.lock.find_by(id:)
      payload = claim&.payload.to_h
      skip = if claim.nil? then "no claim has this id"
      elsif claim.kind != "deal_term" || payload["external_id"] != PAGES + page then "it isn't this project's award"
      elsif payload.values_at("starts_on", "ends_on") == [ starts_on, ends_on ] then "already has these dates"
      elsif !claim.status.in?(%w[new matched needs_review]) then "it is #{claim.status}, no longer waiting"
      elsif payload["starts_on"] != from || payload["ends_on"] then "its dates are now #{payload['starts_on']} to #{payload['ends_on'] || 'no end'}"
      end
      return skipped("claim #{id} (#{page})", skip) if skip

      claim.update!(payload: payload.merge("starts_on" => starts_on, "ends_on" => ends_on))
      say "Claim #{id} (#{page}): #{from} is now #{starts_on} to #{ends_on}"
      true
    end

    def follow_rename(id, from, to)
      award = DealTerm.lock.find_by(id:)
      skip = if award.nil? then "no award has this id"
      elsif award.external_id == PAGES + to then "already at the new address"
      elsif award.external_id != PAGES + from then "it is now under #{award.external_id}"
      elsif !award.verified? then "it is #{award.verification_status}, not published"
      elsif (other = DealTerm.where.not(id:).find_by(external_id: PAGES + to)) then "award #{other.id} already has the new address"
      end
      return skipped("award #{id} (#{from})", skip) if skip

      write(id, external_id: PAGES + to, why: "ARPA-E renamed the project's page; the old address redirects to this one")
      say "Award #{id}: its project page is now #{to}"
    end

    def write(id, why:, **values)
      result = Directory::FactWriter.write(:deal_term, { id:, **values }, verification: { status: "verified", by:, reason: "#{why}; #{reason}" })
      raise "award #{id}: #{result.errors.to_sentence}" unless result.ok?
    end

    def skipped(what, why)
      say "Skipped #{what}: #{why}"
      false
    end
end
