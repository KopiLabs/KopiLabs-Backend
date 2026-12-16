// The kinds of business a person can pick when setting up. The ids must match workspaces.template in the database.
// Add a new kind here AND in a migration (see supabase/migrations/*_more_business_types.sql). Words on screen come from the
// business's own labels, never from this list.
export const INDUSTRIES = [
  { id: "tuition", label: "Tuition or education" },
  { id: "salon", label: "Salon or beauty" },
  { id: "clinic", label: "Clinic or health" },
  { id: "design", label: "Interior design or studio" },
  { id: "general", label: "Something else" },
] as const;
export const INDUSTRY_IDS: readonly string[] = INDUSTRIES.map((i) => i.id);
