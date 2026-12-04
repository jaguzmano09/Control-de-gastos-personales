CREATE OR REPLACE FUNCTION public.preserve_assigned_rollover_category()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  IF OLD.status = 'assigned'
    AND OLD.category_id IS NOT NULL
    AND NEW.status = 'pending'
    AND NEW.category_id IS NULL THEN
    NEW.category_id := OLD.category_id;
    NEW.status := 'assigned';
  END IF;

  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS preserve_assigned_rollover_category ON public.budget_rollover_reviews;
CREATE TRIGGER preserve_assigned_rollover_category
BEFORE UPDATE OF status, category_id ON public.budget_rollover_reviews
FOR EACH ROW
EXECUTE FUNCTION public.preserve_assigned_rollover_category();
