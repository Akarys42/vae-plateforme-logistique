// Labels and formats shared by the tracking page and the administration page.
export const STATUS_LABELS = {
  created: 'Pris en charge',
  in_transit: 'En transit',
  out_for_delivery: 'En cours de livraison',
  delivered: 'Livré',
  returned: 'Retourné',
};

const dateFormat = new Intl.DateTimeFormat('fr-FR', { dateStyle: 'medium', timeStyle: 'short' });
export const formatDate = (value) => dateFormat.format(new Date(value));
