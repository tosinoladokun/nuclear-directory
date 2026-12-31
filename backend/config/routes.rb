Rails.application.routes.draw do
  # Define your application routes per the DSL in https://guides.rubyonrails.org/routing.html

  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check

  # The directory and search results: one page for browsing and searching (#40).
  get "companies" => "directory#index", as: :companies
  get "companies/:slug" => "companies#show", as: :company
  get "plants/:slug" => "plants#show", as: :plant
  get "corrections/new" => "corrections#new", as: :new_correction
  post "corrections" => "corrections#create", as: :corrections
  get "corrections/sent" => "corrections#sent", as: :correction_sent

  # An approved social post's picture (#1062), by its hash.
  get "social-images/:sha256.png" => "social_images#show", as: :social_image, format: false, constraints: { sha256: /\h{64}/ }

  # Link-preview images (#245), one per page, addressed by what they show.
  get "cards/:kind/:digest.png" => "link_cards#show", as: :link_card_default, format: false, constraints: { kind: "default" }
  get "cards/:kind/:key/:digest.png" => "link_cards#show", as: :link_card, format: false,
    constraints: { kind: /plants|companies|categories/ }

  get "about" => "pages#about", as: :about
  get "data" => "pages#data", as: :data
  get "privacy" => "pages#privacy", as: :privacy
  get "disclaimer" => "pages#disclaimer", as: :disclaimer
  get "bot" => "pages#bot", as: :bot
  get "updates" => "updates#index", as: :updates, format: false
  get "updates.atom" => "updates#feed", as: :updates_feed, format: false, defaults: { format: :atom }
  get "sitemap.xml" => "sitemaps#show", as: :sitemap, format: false, defaults: { format: :xml }
  get "robots.txt" => "sitemaps#robots", as: :robots, format: false
  get "llms.txt" => "sitemaps#llms", as: :llms, format: false
  # IndexNow's key file (#742), only for the configured key.
  get ":key.txt" => "index_now#key", as: :index_now_key, format: false, constraints: { key: /[a-zA-Z0-9-]{8,128}/ }
  # A public JSON summary for other sites (#193). GET only.
  get "api/snapshot.json" => "api/snapshots#show", as: :api_snapshot, format: false, defaults: { format: :json }
  # The public API: the newest dataset release as JSON, documented at /api. GET only.
  get "api" => "pages#api", as: :api_docs, format: false
  scope "api/v1", controller: "api/v1", format: false, defaults: { format: :json } do
    get "companies", action: :companies, as: :api_v1_companies
    get "companies/:slug", action: :company, as: :api_v1_company
    get "plants", action: :plants, as: :api_v1_plants
    get "plants/:slug", action: :plant, as: :api_v1_plant
    get "categories", action: :categories, as: :api_v1_categories
    get "(*path)", action: :unknown
  end
  # The MCP server for AI agents (#1058): POST only; GET and DELETE answer 405 from the transport.
  match "mcp" => "mcp#handle", via: %i[get post delete], format: false
  # Data Quality's matching actions (#548): token only, 404 without one configured.
  # Autopilot alerts with their owner session, for the Mac poller (#811).
  get "api/autopilot/alerts" => "api/autopilot/alerts#index", defaults: { format: :json }, as: :api_autopilot_alerts
  # GTM-approved spotlight drafts, with their own token (#896).
  scope "api/social", module: "api/social", defaults: { format: :json } do
    post "approved_drafts" => "approved_drafts#create", as: :api_social_approved_drafts
    get "approved_drafts" => "approved_drafts#index"
    post "approved_drafts/:id/source" => "approved_drafts#source", as: :api_social_approved_draft_source, constraints: { id: /\d+/ }
  end

  scope "api/dq", module: "api/dq", defaults: { format: :json } do
    get "matching" => "matching#index", as: :api_dq_matching
    post "matching" => "matching#create"
    post "matching/undo" => "matching#undo", as: :api_dq_matching_undo
    get "completeness" => "completeness#show", as: :api_dq_completeness
    # The social agent's drafts and posts, for Data Quality's read (#769 shadow).
    get "social_posts" => "social_posts#index", as: :api_dq_social_posts
    post "social_approvals" => "social_approvals#create", as: :api_dq_social_approvals
    get "checker" => "checker#index", as: :api_dq_checker
    # Data Quality's dry-run trial of the pass's research (#998).
    post "pass_trials" => "pass_trials#create", as: :api_dq_pass_trials
    get "pass_trials/:id" => "pass_trials#show", as: :api_dq_pass_trial
    # Data Quality's text fixes (#863): edit only, with reason and source, undoable.
    get "edits" => "edits#index", as: :api_dq_edits
    post "edits" => "edits#create"
    post "edits/undo" => "edits#undo", as: :api_dq_edits_undo
    # Data Quality asks Enrich for up to 5 companies (#1082), as the admin button does.
    post "enrich" => "enrich#create", as: :api_dq_enrich
    # The pipeline's health (#811): today's counts and problems, and the last two weeks.
    get "health" => "health#show", as: :api_dq_health
  end
  # The browser's PostHog traffic, through our site with the visitor's country (#205).
  match "relay/*path" => "relay#forward", via: %i[get post], format: false

  # The home page and its instant search (#41). /search returns a Turbo Frame
  # of grouped results for the home and header search fields.
  root "home#show"
  get "search/index.json" => "search_indexes#show", as: :search_index, format: false, defaults: { format: :json }
  # HTML only: /search.json is a 404, not a missing-template 500.
  get "search" => "search#index", as: :search, format: false

  # The admin (#86): one account, signed in at /admin/session/sign-in. Every
  # decision goes through DataQuality::Review.
  resource :session, only: %i[new create destroy], path: "admin/session", path_names: { new: "sign-in" }
  # Forgot password (#783): a one-time, 15-minute link by email.
  resources :passwords, only: %i[new create edit update], param: :token, path: "admin/session/password"
  namespace :admin do
    # The social agent (#769): each platform's switch, and every post it made.
    get "social" => "social#show", as: :social
    # Whether the pipeline runs alone (#811).
    get "health" => "health#show", as: :health
    # Data Quality's daily pass (#998): its switch, off until a person turns it on.
    patch "health/dq-pass" => "health#dq_pass", as: :health_dq_pass
    # The monthly open dataset release (#950): the draft, Rebuild, Dry run and Publish.
    get "dataset-releases" => "dataset_releases#show", as: :dataset_releases
    post "dataset-releases/build" => "dataset_releases#build", as: :dataset_releases_build
    post "dataset-releases/:id/dry-run" => "dataset_releases#dry_run", as: :dataset_release_dry_run, constraints: { id: /\d+/ }
    post "dataset-releases/:id/publish" => "dataset_releases#publish", as: :dataset_release_publish, constraints: { id: /\d+/ }
    patch "social/:platform" => "social#update", as: :social_channel, constraints: { platform: /x|linkedin/ }
    post "social/draft_now" => "social#draft_now", as: :social_draft_now
    post "social/posts/:id/send" => "social#send_draft", as: :social_send_draft
    post "social/posts/:id/cancel" => "social#cancel_queued", as: :social_cancel_queued
    post "social/by_hand" => "social#by_hand", as: :social_by_hand
    post "social/posts/:id/reconcile" => "social#reconcile", as: :social_reconcile
    # Change your password (#783).
    resource :password, only: %i[edit update]
    # Admin v2 (#201): Overview, Sources, Checks (where claims and pending
    # facts are approved) and Correction requests. The actions underneath
    # are today's: candidates, pending facts, corrections, facts.
    root "overview#show"
    get "sources" => "sources#index", as: :sources
    get "sources/search" => "sources#search", as: :sources_search
    get "sources/:key" => "sources#show", as: :source, constraints: { key: /[a-z0-9_-]+/ }
    get "status", to: redirect("/admin")
    # Today (#373): the day's review in four steps. Checks stays as step 3's list.
    # Tosin's inbox (#548): what he decides.
    get "inbox" => "inbox#show", as: :inbox
    post "inbox/yes_all" => "inbox#yes_all", as: :inbox_yes_all
    post "inbox/records/:type/:id/:decision" => "inbox#decide_record", as: :inbox_decide_record,
      constraints: { type: /Organization|Facility/, id: /\d+/, decision: /yes|no/ }
    post "inbox/company/:id/:decision" => "inbox#decide_company", as: :inbox_decide_company, constraints: { id: /\d+/, decision: /yes|no/ }
    post "inbox/selected" => "inbox#decide_selected", as: :inbox_decide_selected
    post "inbox/undo" => "inbox#undo", as: :inbox_undo
    # Data Quality's take-off proposals (#863): Yes takes off (reversible), No keeps; one row or a whole set.
    post "inbox/takeoffs/:id/:decision" => "inbox#decide_takeoff", as: :inbox_decide_takeoff, constraints: { id: /\d+/, decision: /yes|no/ }
    post "inbox/takeoff_sets/:batch/:decision" => "inbox#decide_takeoff_set", as: :inbox_decide_takeoff_set, constraints: { batch: /[\w-]+/, decision: /yes|no/ }
    # Suggest a company (#752): a name, website or link; found in the background.
    post "inbox/suggest" => "inbox#suggest", as: :inbox_suggest
    post "inbox/:candidate_id/:decision" => "inbox#decide", as: :inbox_decide, constraints: { decision: /yes|no/ }
    get "today" => "today#show", as: :today
    post "today/list" => "today#list", as: :today_list
    # Step 3 (#373 part C): each fact with Joy's and Aminah's verdicts, decided here.
    get "today/review" => "today#review", as: :today_review
    post "today/review/agreed" => "today#agreed", as: :today_review_agreed
    post "today/review/undo" => "today#undo_decision", as: :today_review_undo
    post "today/review/:candidate_id/:decision" => "today#decide", as: :today_review_decide,
      constraints: { candidate_id: /\d+/, decision: /accept|reject|close/ }
    post "today/steps/:step" => "today#done", as: :today_step, constraints: { step: /crawl|list/ }
    delete "today/steps/:step" => "today#undo", constraints: { step: /crawl|list/ }
    get "checks" => "checks#show", as: :checks
    # Where it appears (#166): what the public sees of the directory, and where.
    get "where-it-appears" => "outputs#show", as: :outputs
    # Removed (#166): everything off the site now, with the decision that took it off.
    get "removed" => "removed#show", as: :removed
    # Data Quality's recommendations (#306): paste its list, see exactly
    # what Accept will do, then accept them as one decision.
    scope "checks/recommendations", as: :recommendations do
      get "/" => "recommendations#show"
      post "/" => "recommendations#create"
      post "accept" => "recommendations#accept", as: :accept
    end
    # Live (#201 part 2): every record with Data Quality's tag filters, and
    # a company's or plant's Record page.
    get "live" => "live#show", as: :live
    # Add a record by hand (#202): previewed with a GET, created with a POST.
    get "records/new" => "new_records#new", as: :new_record
    post "records" => "new_records#create", as: :new_records
    scope "records/:type/:id", as: :record, constraints: { type: /Organization|Facility/, id: /\d+/ } do
      get "/" => "records#show"
      get "edit" => "records#edit", as: :edit
      patch "/" => "records#update"
      # Merge into… (#142): pick the record it's the same as, see what moves, confirm.
      get "merge" => "records#merge", as: :merge
      post "merge" => "records#perform_merge"
      # Add a fact by hand (#202): previewed with a GET, added with a POST.
      get "facts/new" => "record_facts#new", as: :new_fact
      post "facts" => "record_facts#create", as: :facts
      # Publish a record not yet public (#202): previewed, then confirmed.
      get "publish" => "record_publish#show", as: :publish
      post "publish" => "record_publish#create"
      # Enrich (#479): read a company's own pages against the field list, and decide what they found here.
      get "enrich" => "record_enrich#show", as: :enrich
      post "enrich" => "record_enrich#create"
      post "enrich/agreed" => "record_enrich#agreed", as: :enrich_agreed
      post "enrich/:candidate_id/:decision" => "record_enrich#decide", as: :enrich_decide,
        constraints: { candidate_id: /\d+/, decision: /approve|reject/ }
    end
    # Change status on a plant or a unit (#316): the form previews with a GET.
    scope "facilities/:id/status", as: :facility_status, constraints: { id: /\d+/ } do
      get "/" => "status_changes#edit"
      patch "/" => "status_changes#update"
    end
    # "Same as…" (#391): settle a claim's company that's still a question.
    get "candidates/:id/settle" => "candidate_settles#show", as: :candidate_settle, constraints: { id: /\d+/ }
    post "candidates/:id/settle" => "candidate_settles#create", constraints: { id: /\d+/ }
    resources :candidates, only: %i[index edit update] do
      collection do
        post :approve
        post :approve_all, path: "approve-all"
        post :reject
        post :close
      end
    end
    resources :pending_facts, only: :index, path: "pending" do
      collection do
        post :approve
        post :reject
      end
    end
    resources :leads, only: %i[index create] do
      collection { post :refresh }
      member do
        post :research
        post :covered
        post :ignore
        post :reopen
      end
    end
    resources :corrections, only: :index do
      member do
        post :start
        post :fix
        post :dismiss
        post :reopen
      end
    end
    # News items (#863): find one, edit its text, undo the last edit.
    get "news" => "news_items#index", as: :news_items
    scope "news/:id", as: :news_item, constraints: { id: /\d+/ } do
      get "/" => "news_items#show"
      get "edit" => "news_items#edit", as: :edit
      patch "/" => "news_items#update"
      post "undo" => "news_items#undo", as: :undo
    end
    scope "facts/:type/:id", as: :fact, constraints: { type: /[A-Z][A-Za-z]+/, id: /\d+/ } do
      get "/" => "facts#show"
      post "unpublish" => "facts#unpublish", as: :unpublish
      post "republish" => "facts#republish", as: :republish
      # Edit a unit or a link (#201, related items on a Record): the Record's edit flow.
      get "edit" => "records#edit", as: :edit, defaults: { page: "fact" }
      patch "/" => "records#update", defaults: { page: "fact" }
    end
  end

  # Living reference for the design system (see DESIGN.md). Not public.
  get "design" => "design_system#show", as: :design_system if Rails.env.local?
  # Development shows Rails' debug page for a 404; this previews the real one.
  get "design/not-found/*path" => "errors#not_found", format: false if Rails.env.local?

  # Render dynamic PWA files from app/views/pwa/* (remember to link manifest in application.html.erb)
  # get "manifest" => "rails/pwa#manifest", as: :pwa_manifest
  # get "service-worker" => "rails/pwa#service_worker", as: :pwa_service_worker

  # Defines the root path route ("/")
  # root "posts#index"
end
